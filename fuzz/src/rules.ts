/**
 * Differential testing of the official schemas' rules (spec/packages.md §6,
 * spec/rules.md): generated values and near misses of @haus-fmt/money,
 * @haus-fmt/geo, @haus-fmt/net and std/uuid, decoded as whole values (rules.md Appendix A,
 * `=TYPE HEX`) with their schemas (test-suite/rules/schemas/, byte for byte
 * the live files), and of fuzz/rules/costly.schema.haus, by every rule-language runner, compared line by line:
 * verdict, place and message, or the error code. The first runner is the one
 * the others are compared with (Lean's model, when it is given). See
 * ../README.md, "Rules".
 *
 *   node fuzz/src/rules.ts [--count N] [--seed S] [--schemas money,geo,net,std-uuid,costly] [--runners lean,rust,…] [--out DIR]
 *
 * `--count` is the number of cases for each schema. The runners are those of
 * rule-diff.ts (rule-runners.ts), with TypeScript's always.
 */
import { mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import { claimFolder } from "./folder.ts"
import { COMMENTS, Rng } from "./generate.ts"
import { RULE_RUNNERS, strayLine } from "./rule-runners.ts"
import { runProgram, timeoutFor } from "./spawn.ts"
import { saysStepBudget } from "./step-budget.ts"

const { values: args } = parseArgs({
  options: {
    count: { type: "string", default: "5000" },
    seed: { type: "string", default: String(Date.now() % 1_000_000) },
    schemas: { type: "string" },
    runners: { type: "string" },
    out: { type: "string", default: "fuzz/.out/rules" },
  },
})
const count = Number(args.count)
const seed = Number(args.seed)
const out = args.out!
const root = new URL("../..", import.meta.url).pathname

// ── the schemas ──────────────────────────────────────────────

interface Suite {
  /** The schema's name in `folder`. */
  readonly name: string
  readonly folder: string
  readonly types: readonly string[]
}

const OFFICIAL = "test-suite/rules/schemas"
const SUITES: readonly Suite[] = [
  { name: "money", folder: OFFICIAL, types: ["Money", "Currency"] },
  { name: "geo", folder: OFFICIAL, types: ["LatLng", "BBox"] },
  { name: "std-uuid", folder: OFFICIAL, types: ["Uuid"] },
  { name: "net", folder: OFFICIAL, types: ["Url", "Email", "Ipv4", "Ipv6", "Ip"] },
  // Not official: rules that cost as much as they may, on small values.
  { name: "costly", folder: "fuzz/rules", types: ["Plain", "Plains", "Texts", "Hidden"] },
]

interface Case {
  readonly type: string
  readonly text: string
}

// ── generating: formatting ───────────────────────────────────

/** Space between tokens: mostly none or one, sometimes a line break or a comment. */
function sp(r: Rng): string {
  const x = r.next()
  if (x < 0.5) return ""
  if (x < 0.85) return " "
  if (x < 0.93) return r.pick(["\n", "\t", "\r\n", "  "])
  return r.pick([" ", "\n"]) + r.pick(COMMENTS) + r.pick(["", " "])
}

/** Between a tag and its `(`: on the same line (a line break makes it two values). */
const tagSp = (r: Rng) => (r.chance(0.9) ? "" : r.chance(0.95) ? r.pick([" ", "\t", "  "]) : "\n")

/** `Tag(a, b)`, with varied spacing and sometimes a trailing comma. */
function call(r: Rng, tag: string, xs: readonly string[]): string {
  if (xs.length === 0) return tag + (r.chance(0.3) ? "()" : "")
  const inner = xs.map((x) => sp(r) + x + sp(r)).join(",")
  return `${tag}${tagSp(r)}(${inner}${r.chance(0.05) ? "," + sp(r) : ""})`
}

/** Removes, inserts or replaces a character now and then (40% of the near misses are syntax). */
const NOISE = ["0", "9", "-", ".", "e", "E", "_", "x", ",", "(", ")", "{", "}", " ", "\n", "A", "Z", "a", "é", "\0", "/", "*"]
function mutate(r: Rng, s: string): string {
  const cs = [...s]
  for (let k = 1 + r.int(2); k > 0; k--) {
    const at = r.int(cs.length + 1)
    switch (r.int(5)) {
      case 0: cs.splice(at, 1); break
      case 1: cs.splice(at, 0, r.pick(NOISE)); break
      case 2: cs.splice(at, 1, r.pick(NOISE)); break
      case 3: cs.splice(at, 0, ...cs.slice(at, at + 1 + r.int(4))); break
      case 4: cs.length = at; break
    }
  }
  return cs.join("")
}

/** Values of other kinds, where a number or a tag goes. */
const OTHER_KINDS = ['"EUR"', '"90"', "true", "false", "[]", "[1]", "{}", "{ a: 1 }", 'x"00"', "Some(1)", "None"]

// ── generating: numbers ──────────────────────────────────────

const view = new DataView(new ArrayBuffer(8))
const bitsOf = (x: number): bigint => (view.setFloat64(0, x), view.getBigUint64(0))
const ofBits = (b: bigint): number => (view.setBigUint64(0, b), view.getFloat64(0))

/** The next float away from zero (for x ≥ 0 towards +∞, for x < 0 towards −∞), and the one towards zero. */
const away = (x: number) => ofBits(bitsOf(x) + 1n)
const towards = (x: number) => (x === 0 ? -0 : ofBits(bitsOf(x) - 1n))

/** `m · 2^e` exactly in decimal. */
function dyadic(m: bigint, e: number): string {
  const neg = m < 0n
  const a = neg ? -m : m
  let s: string
  if (e >= 0) s = (a << BigInt(e)).toString()
  else {
    const digits = (a * 5n ** BigInt(-e)).toString().padStart(-e + 1, "0")
    const cut = digits.length + e
    s = `${digits.slice(0, cut)}.${digits.slice(cut)}`.replace(/\.?0+$/, "")
  }
  return (neg ? "-" : "") + s
}

/** A finite float as `m · 2^e`. */
function parts(x: number): [bigint, number] {
  const b = bitsOf(x)
  const exp = Number((b >> 52n) & 0x7ffn)
  const frac = b & ((1n << 52n) - 1n)
  const m = exp === 0 ? frac : frac | (1n << 52n)
  const sign = b >> 63n ? -1n : 1n
  return [sign * m, (exp === 0 ? 1 : exp) - 1075]
}

/** The exact decimal value of a finite float. */
const exact = (x: number) => (Object.is(x, -0) ? "-0" : dyadic(...parts(x)))

/** The exact decimal value halfway between two adjacent finite floats of the same sign. */
function halfway(x: number, y: number): string {
  const [m1, e1] = parts(x)
  const [m2, e2] = parts(y)
  const e = Math.min(e1, e2)
  const sum = (m1 << BigInt(e1 - e)) + (m2 << BigInt(e2 - e))
  return dyadic(sum, e - 1)
}

/** A decimal literal nudged just above (`+`) or below (`-`) its value in magnitude, by digits far past the float's precision. */
function nudge(lit: string, up: boolean): string {
  const s = lit.includes(".") ? lit : lit + "."
  if (up) return s + "00000001"
  // Below in magnitude: …x - 10^-k, as digits: the last nonzero digit decreased, followed by nines.
  const digits = s.replace(/\.$/, ".0")
  const i = digits.search(/[1-9][0]*$/)
  if (i < 0) return digits
  return digits.slice(0, i) + String(Number(digits[i]) - 1) + digits.slice(i + 1).replace(/0/g, "9") + "9".repeat(8)
}

/** A float written in one of its spellings: shortest, fixed, with an exponent, as an integer, hex or binary when it is one. */
function spell(r: Rng, x: number): string {
  if (Object.is(x, -0)) return r.pick(["-0", "-0.0", "-0e0", "-0.000e-10", "-0E+5", "-0x0", "-0b0", "-0.0_0"])
  if (x === 0) return r.pick(["0", "0.0", "0e0", "0.000", "0E-7", "0x0", "0b0"])
  const neg = x < 0 ? "-" : ""
  const a = Math.abs(x)
  const k = r.int(10)
  if (Number.isInteger(a) && a < 2 ** 53) {
    const n = BigInt(a)
    if (k === 0) return neg + "0x" + n.toString(16)[r.chance(0.5) ? "toUpperCase" : "toLowerCase"]()
    if (k === 1) return neg + "0b" + n.toString(2)
    if (k === 2) return neg + n.toString() + ".0"
    if (k === 3 && n >= 10n) return neg + n.toString().split("").join("_")
    if (k === 4 && n % 10n === 0n) return neg + (n / 10n).toString() + "e1"
    if (k === 5) {
      const z = 1 + r.int(3)
      return neg + n.toString() + "0".repeat(z) + "e-" + z
    }
  }
  if (k === 6 && exact(x).length <= 1000) return exact(x)
  if (k === 7) return neg + a.toExponential().replace("e+", r.pick(["e", "E+", "e+"]))
  if (k === 8) return neg + a.toPrecision(1 + r.int(21))
  return String(x)
}

/** A latitude (bound 90) or longitude (bound 180), weighted towards the edges of the range. */
function coordinate(r: Rng, bound: number): string {
  const k = r.next()
  const edge = r.pick([bound, -bound, bound, -bound, 0, -0])
  if (k < 0.25) {
    // At an edge, or one float either side of it.
    const x = r.pick([edge, edge, away(edge), towards(edge)])
    return spell(r, Object.is(edge, -0) && r.chance(0.5) ? -0 : x)
  }
  if (k < 0.37) {
    // Halfway to the next float beyond a bound (ties to even: onto the bound), and a hair either side.
    const b = r.pick([bound, -bound])
    const lit = halfway(b, away(b))
    return r.pick([lit, nudge(lit, true), nudge(lit, false), lit.slice(0, lit.length - 1 - r.int(5))])
  }
  if (k < 0.47) {
    // Literals that round onto the edge, or just past it: 90.000…01, 89.999…9.
    const zeros = r.pick([5, 10, 13, 14, 15, 16, 17, 20, 25, 40])
    const sign = edge < 0 || Object.is(edge, -0) ? "-" : ""
    const a = Math.abs(edge)
    return r.chance(0.5) ? `${sign}${a}.${"0".repeat(zeros)}1` : `${sign}${a === 0 ? 0 : a - 1}.${"9".repeat(zeros)}`
  }
  if (k < 0.62) {
    // Anywhere in the range, with any precision.
    const x = (r.next() * 2 - 1) * bound
    return spell(r, r.chance(0.3) ? Math.round(x) : r.chance(0.5) ? Number(x.toFixed(r.int(8))) : x)
  }
  if (k < 0.72) {
    // Out of range, near and far.
    const x = (bound + r.pick([1e-9, 0.5, 1, 10, 90, 1000, 1e10]) * r.next()) * (r.chance(0.5) ? -1 : 1)
    return spell(r, x)
  }
  if (k < 0.78) return r.pick(["NaN", "Infinity", "NegInfinity"])
  // Not numbers: rejected by every parser.
  if (k < 0.8) return r.pick(["-Infinity", "nan", "Inf", "-NaN", "+1", ".5", "5.", "1e", "0x", "00", "-00", "01.5"])
  if (k < 0.88) {
    // Huge and tiny exponents: overflow, underflow to (negative) zero, subnormals, the exponent limit (6144).
    return r.pick([
      "1e308", "1.7976931348623157e308", "1.7976931348623158e308", "1.8e308", "-1.8e308", "1e400", "-1e400", "1e6144", "1e6145",
      "5e-324", "-5e-324", "1e-400", "-1e-400", "2.4703282292062327e-324", "2.4703282292062328e-324", "-2.4703282292062328e-324",
      "4.9406564584124654e-324", "2.2250738585072014e-308", "1e-6144", "-1e-6144", "0e6144", "-0e-6144",
      `9${"0".repeat(r.pick([1, 300, 400]))}e-${r.pick([300, 400, 401])}`, "0.000000000000000000001", "-0.000000000000000000001",
      exact(5e-324), exact(-5e-324), halfway(2 ** -1022, away(2 ** -1022)),
    ])
  }
  if (k < 0.94) {
    // Many digits.
    return r.pick([
      `${bound}.${"0".repeat(400)}1`, `-${bound}.${"0".repeat(400)}1`, `0.${"0".repeat(330)}1`, "9".repeat(r.pick([20, 309, 400])),
      `${bound - 1}.${"9".repeat(r.pick([16, 17, 30, 400]))}`, "1_8_0", "9_0.0_0", `${bound}${"0".repeat(r.pick([2, 300]))}e-${r.pick([2, 300])}`,
      `${bound}.${"0".repeat(997 - String(bound).length)}1`, `${bound}.${"0".repeat(998 - String(bound).length)}1`,
    ])
  }
  return r.pick(OTHER_KINDS)
}

const LAT = (r: Rng) => coordinate(r, 90)
const LNG = (r: Rng) => coordinate(r, 180)

/** A point: mostly two coordinates, sometimes the wrong shape. */
function latLng(r: Rng, lat = LAT(r), lng = LNG(r)): string {
  if (r.chance(0.9)) return call(r, "LatLng", [lat, lng])
  return r.pick([
    call(r, "LatLng", [lat]),
    call(r, "LatLng", [lat, lng, LNG(r)]),
    call(r, "LatLng", []),
    `LatLng${tagSp(r)}{ lat: ${lat}, lng: ${lng} }`,
    call(r, r.pick(["Latlng", "LatLon", "Point", "LATLNG"]), [lat, lng]),
    call(r, "LatLng", [`"${lat}"`, lng]),
    `[${lat}, ${lng}]`,
    call(r, "BBox", [lat, lng]),
  ])
}

/** A box: corners in or out of order, across the antimeridian, at ±180, with -0 and 0. */
function bbox(r: Rng): string {
  const k = r.next()
  let a: string, b: string, c: string, d: string
  if (k < 0.3) {
    // Ordered or swapped latitudes, some of them equal, -0 and 0, one float apart.
    const x = (r.next() * 2 - 1) * 90
    const y = r.pick([x, -x, (r.next() * 2 - 1) * 90, away(x), towards(x), x === 0 ? -0 : x])
    const pair = r.pick<[number, number]>([[x, y], [y, x], [0, -0], [-0, 0], [-0, -0], [90, -90], [-90, 90], [90, 90], [-1e-300, -1e-301], [-1e-301, -1e-300]])
    ;[a, c] = [spell(r, pair[0]), spell(r, pair[1])]
    ;[b, d] = [LNG(r), LNG(r)]
  } else if (k < 0.5) {
    // Longitudes across the antimeridian, at ±180, from -180 to 180.
    const lngs = r.pick<[string, string]>([["170", "-170"], ["-170", "170"], ["180", "-180"], ["-180", "180"], ["180", "180"], ["-180", "-180"],
      ["0", "-0"], ["-0", "0"], ["179.99999999999997", "-179.99999999999997"], [String(away(180)), "-180"], ["180", String(-away(180))]])
    ;[a, c] = r.chance(0.7) ? ["-10", "10"] : [LAT(r), LAT(r)]
    ;[b, d] = lngs.map((s) => (r.chance(0.8) ? s : spell(r, Number(s)))) as [string, string]
  } else {
    ;[a, b, c, d] = [LAT(r), LNG(r), LAT(r), LNG(r)]
  }
  const sw = r.chance(0.93) ? call(r, "LatLng", [a, b]) : latLng(r, a, b)
  const ne = r.chance(0.93) ? call(r, "LatLng", [c, d]) : latLng(r, c, d)
  if (r.chance(0.93)) return call(r, "BBox", [sw, ne])
  return r.pick([
    call(r, "BBox", [sw]),
    call(r, "BBox", [sw, ne, ne]),
    call(r, "BBox", [a, b]),
    call(r, "BBox", [sw, a]),
    `BBox${tagSp(r)}{ sw: ${sw}, ne: ${ne} }`,
    call(r, "Bbox", [sw, ne]),
    sw,
  ])
}

// ── generating: money ────────────────────────────────────────

const UPPER = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
const LOWER = "abcdefghijklmnopqrstuvwxyz"

/** A tag of 2–4 characters (sometimes 1 or 5–6): mostly capitals, sometimes lowercase, digits, `_`, non-ASCII. */
function tag(r: Rng): string {
  if (r.chance(0.05)) return r.pick(["EUR", "USD", "CHF", "BTC", "XXX", "AAA", "ZZZ", "NaN", "Infinity", "NegInfinity", "Some", "None", "Money", "Currency"])
  const n = r.pick([2, 3, 3, 3, 3, 3, 4, 4, 1, 5, 6])
  const odd = r.chance(0.35)
  let s = ""
  for (let i = 0; i < n; i++) {
    if (!odd || r.chance(0.65)) s += r.pick([...UPPER])
    else if (i === 0 && r.chance(0.8)) s += r.pick([...UPPER])
    else if (r.chance(0.92)) s += r.pick([...LOWER, ..."0123456789", "_"])
    // Not in a tag: the letters around A and Z, non-ASCII capitals.
    else s += r.pick(["Ä", "É", "@", "["])
  }
  return s
}

/** A payload for a currency's tag: rejected by the rule, whatever it is. */
const PAYLOADS = ["(1)", "(1, 2)", "()", " {}", "{ a: 1 }", "([])", '("x")', "(EUR)", "(USD(1))", "({})", "(-0)"]

function currency(r: Rng): string {
  const k = r.next()
  const t = tag(r)
  if (k < 0.8) return t
  if (k < 0.93) return t + r.pick(PAYLOADS)
  return r.pick([...OTHER_KINDS, "eur", "Eur", "1", "-0", "EUR EUR", "EUR,", "EUR // note\n", "/* c */ EUR"])
}

/** An amount: a Decimal in every spelling, at the number limits, and things that aren't Decimals. */
function amount(r: Rng): string {
  const k = r.next()
  if (k < 0.3) return r.pick(["0", "-0", "19.90", "19.9", "0.000", "-0.00", "1e3", "1E+3", "15e-2", "-1.50e-2", "0.00005", "100", "1_000.000_1"])
  if (k < 0.55) {
    const int = String(r.int(10 ** r.int(9)))
    const frac = r.chance(0.5) ? "." + String(r.int(10 ** (1 + r.int(6)))).padStart(1 + r.int(6), "0") : ""
    const exp = r.chance(0.2) ? r.pick(["e", "E"]) + r.pick(["", "+", "-"]) + String(r.int(400)) : ""
    return (r.chance(0.3) ? "-" : "") + int + frac + exp
  }
  if (k < 0.65) return r.pick(["0x1F", "-0x0", "0xff", "0b101", "-0b0", "0x" + "f".repeat(r.pick([8, 16, 17, 40]))])
  if (k < 0.8) {
    // At the number limits: 1000 characters, exponents up to 6144.
    return r.pick([
      "1".repeat(r.pick([20, 39, 40, 309, 999, 1000, 1001])), `0.${"0".repeat(r.pick([20, 400, 997, 998]))}1`,
      `1e${r.pick(["6144", "-6144", "6145", "-6145", "+6144", "06144", "2147483648"])}`, `9.99e6144`, `-1.5e-6144`,
      `-0e${r.pick(["5", "-5", "6144", "6145"])}`, `${"9".repeat(r.pick([30, 400]))}.${"9".repeat(r.pick([30, 400]))}`,
    ])
  }
  if (k < 0.9) return coordinate(r, 90)
  return r.pick(["NaN", "Infinity", "NegInfinity", '"19.90"', "true", "[]", "{}", "EUR", "+1", ".5", "1.", "1e", "01"])
}

function money(r: Rng): string {
  if (r.chance(0.9)) return call(r, "Money", [amount(r), currency(r)])
  return r.pick([
    call(r, "Money", [amount(r)]),
    call(r, "Money", [amount(r), currency(r), amount(r)]),
    call(r, "Money", [currency(r), amount(r)]),
    `Money${tagSp(r)}{ amount: ${amount(r)}, currency: ${currency(r)} }`,
    call(r, r.pick(["money", "MONEY", "Mony", "Amount"]), [amount(r), currency(r)]),
    call(r, "Money", [amount(r), call(r, "Money", [amount(r), currency(r)])]),
    currency(r),
    "Money",
  ])
}

// ── generating: uuids ────────────────────────────────────────

const HEX = "0123456789abcdef"
/** Where the text form has its hyphens. */
const HYPHENS = [8, 13, 18, 23]

/** A UUID's text: lowercase, any version and variant, sometimes the nil or the max UUID. */
function uuidText(r: Rng): string {
  if (r.chance(0.05)) return r.pick(["00000000-0000-0000-0000-000000000000", "ffffffff-ffff-ffff-ffff-ffffffffffff"])
  let s = ""
  for (let i = 0; i < 36; i++) s += HYPHENS.includes(i) ? "-" : r.pick([...HEX])
  return s
}

/** Characters that are near a lowercase hexadecimal digit or a hyphen, and aren't one. */
const NOT_HEX = ["A", "B", "F", "G", "g", "z", "/", ":", "`", "@", "_", " ", "\t", "\n", "\0", "٧", "０", "ａ", "é", "‐", "−", "–", "{", "}"]

/** A near miss of a text: a character off, a hyphen moved or gone, a length off, another spelling. */
function nearUuid(r: Rng, s: string): string {
  const cs = [...s]
  switch (r.int(10)) {
    case 0: {
      // One digit or all of them in uppercase.
      if (r.chance(0.5)) return s.toUpperCase()
      const i = r.pick([...cs.keys()].filter((k) => !HYPHENS.includes(k)))
      cs[i] = cs[i]!.toUpperCase() === cs[i] ? "A" : cs[i]!.toUpperCase()
      return cs.join("")
    }
    case 1:
      cs[r.int(cs.length)] = r.pick(NOT_HEX)
      return cs.join("")
    case 2: {
      // A hyphen moved, or a digit in its place.
      const h = r.pick(HYPHENS)
      cs[h] = r.pick([...HEX])
      if (r.chance(0.5)) cs[r.int(cs.length)] = "-"
      return cs.join("")
    }
    case 3:
      return r.chance(0.5) ? s.slice(0, 35) : s + r.pick([...HEX, "-"])
    case 4:
      return r.chance(0.5) ? s.slice(1) : r.pick([...HEX]) + s
    case 5:
      return r.pick([`{${s}}`, `urn:uuid:${s}`, `URN:UUID:${s}`, `(${s})`])
    case 6:
      return s.replaceAll("-", r.chance(0.8) ? "" : "_")
    case 7:
      return r.pick([" ", "\n", "\t", "\r\n"]) + s + r.pick(["", " "])
    case 8:
      return r.pick(["", "-", "0", "uuid", "nil", "0".repeat(36), "-".repeat(36), "0".repeat(32), s + s])
    default:
      // The same length, everything shifted by one: hyphens in the wrong places.
      return s.slice(1) + r.pick([...HEX])
  }
}

/** A haus string for `s`: plain, or with some characters escaped (the rule is on the decoded string). */
function quoted(r: Rng, s: string): string {
  const k = r.next()
  const escape = (c: string) => {
    if (c === '"') return '\\"'
    if (c === "\\") return "\\\\"
    if (c === "\n") return r.chance(0.5) ? "\\n" : "\\u{a}"
    if (c === "\t") return "\\t"
    if (c === "\r") return "\\r"
    const cp = c.codePointAt(0)!
    // Controls and bidi controls can't be raw in a string (spec §4).
    if (cp < 0x20 || (cp >= 0x7f && cp <= 0x9f) || (cp >= 0x202a && cp <= 0x202e) || (cp >= 0x2066 && cp <= 0x2069)) return `\\u{${cp.toString(16)}}`
    return c
  }
  if (k < 0.85) return `"${[...s].map(escape).join("")}"`
  // Some characters as \u{…}, in either case and with leading zeros.
  return `"${[...s].map((c) => (r.chance(0.2) ? `\\u{${r.pick(["", "0", "00"])}${c.codePointAt(0)!.toString(16)[r.chance(0.5) ? "toUpperCase" : "toLowerCase"]()}}` : escape(c))).join("")}"`
}

function uuid(r: Rng): string {
  const k = r.next()
  const text = uuidText(r)
  const s = k < 0.45 ? text : k < 0.93 ? nearUuid(r, text) : r.pick(["", "x", "0190c7a8-5b6e-7d3f-9a41", text.toUpperCase(), "\u{202E}" + text])
  if (r.chance(0.92)) return call(r, "Uuid", [quoted(r, s)])
  return r.pick([
    call(r, "Uuid", []),
    call(r, "Uuid", [quoted(r, s), quoted(r, s)]),
    call(r, r.pick(["uuid", "UUID", "Guid", "Id"]), [quoted(r, s)]),
    call(r, "Uuid", [r.pick(OTHER_KINDS)]),
    call(r, "Uuid", [`x"${"00".repeat(16)}"`]),
    `Uuid${tagSp(r)}{ text: ${quoted(r, s)} }`,
    quoted(r, s),
    "Uuid",
  ])
}

// ── generating: net ──────────────────────────────────────────

const ANY_HEX = "0123456789abcdefABCDEF"
const ALNUM = UPPER + LOWER + "0123456789"
const chars = (r: Rng, from: string, n: number) => Array.from({ length: n }, () => r.pick([...from])).join("")
/** Characters near the ones a URL, an address or an IP takes, and some it never does. */
const NET_NOISE = ["%", ":", "/", "?", "#", "[", "]", "@", ".", "-", " ", "\t", "\n", "\0", "ü", "é", "٣", "０", "\\", '"', "<", "|", "{", "^", "`", "\u{202E}"]

/** A small edit of a text: a character removed, inserted, replaced or doubled, the end cut off. */
function nearText(r: Rng, s: string): string {
  const cs = [...s]
  for (let k = 1 + r.int(2); k > 0; k--) {
    const at = r.int(cs.length + 1)
    switch (r.int(5)) {
      case 0: cs.splice(at, 1); break
      case 1: cs.splice(at, 0, r.pick(NET_NOISE)); break
      case 2: cs.splice(at, 1, r.chance(0.5) ? r.pick(NET_NOISE) : r.pick([...ALNUM])); break
      case 3: cs.splice(at, 0, ...cs.slice(at, at + 1 + r.int(3))); break
      case 4: cs.length = at; break
    }
  }
  return cs.join("")
}

/** An octet: mostly 0–255, sometimes with a leading zero, too large or empty. */
const octet = (r: Rng) => (r.chance(0.85) ? String(r.int(256)) : r.pick(["256", "300", "999", "01", "00", "007", "1000", ""]))
const ipv4Text = (r: Rng) => Array.from({ length: r.chance(0.9) ? 4 : r.pick([3, 5]) }, () => octet(r)).join(".")

/** An IPv6 text: up to ten groups of 1–5 hex digits, an IPv4 tail, "::" none, once or twice, sometimes a zone id. */
function ipv6Text(r: Rng): string {
  const n = r.chance(0.8) ? r.int(9) : r.pick([9, 10])
  const groups = Array.from({ length: n }, () => chars(r, ANY_HEX, r.chance(0.95) ? 1 + r.int(4) : 5))
  if (r.chance(0.3)) groups.splice(Math.max(0, groups.length - 2), 2, ipv4Text(r))
  let s = groups.join(":")
  for (let k = r.chance(0.6) ? 1 : r.chance(0.3) ? 2 : 0; k > 0; k--) {
    const at = r.int(s.length + 1)
    s = s.slice(0, at) + "::" + s.slice(at)
  }
  return s + (r.chance(0.03) ? r.pick(["%eth0", "%1", "%"]) : "")
}

/** A part of a URL from `from`, some characters percent-encoded (now and then badly). */
function urlPart(r: Rng, from: string, max: number): string {
  let s = ""
  for (let n = r.int(max + 1); n > 0; n--) s += r.chance(0.1) ? "%" + chars(r, ANY_HEX, r.chance(0.95) ? 2 : 1) : r.pick([...from])
  return s
}
const URL_CHARS = ALNUM + "-._~!$&'()*+,;=:@"

/** A URI: a scheme, an authority (a name, an IPv4, an IPv6 or IPvFuture in brackets) or a path, a query, a fragment. */
function urlText(r: Rng): string {
  let s = r.pick(["http", "https", "mailto", "urn", "file", "ftp", "tel", "a", "git+ssh", "x-y.z", "H2"]) + ":"
  switch (r.int(4)) {
    case 0:
      s += "//" + (r.chance(0.2) ? urlPart(r, ALNUM + "-._~!$&'()*+,;=:", 8) + "@" : "")
      s += r.pick([
        () => urlPart(r, ALNUM + "-._~!$&'()*+,;=", 12),
        () => chars(r, ALNUM, 1 + r.int(8)) + "." + r.pick(["org", "com", "de"]),
        () => ipv4Text(r),
        () => `[${ipv6Text(r)}]`,
        () => `[${r.pick(["v", "V"])}${chars(r, ANY_HEX, 1 + r.int(3))}.${urlPart(r, ALNUM + ":", 6)}]`,
      ])()
      if (r.chance(0.3)) s += ":" + (r.chance(0.9) ? String(r.int(70000)) : "")
      for (let n = r.int(4); n > 0; n--) s += "/" + urlPart(r, URL_CHARS, 8)
      break
    case 1:
      s += "/" + (r.chance(0.7) ? urlPart(r, URL_CHARS, 8) : "")
      break
    case 2:
      s += urlPart(r, URL_CHARS, 10)
      for (let n = r.int(3); n > 0; n--) s += "/" + urlPart(r, URL_CHARS, 6)
      break
  }
  if (r.chance(0.3)) s += "?" + urlPart(r, URL_CHARS + "/?", 12)
  if (r.chance(0.2)) s += "#" + urlPart(r, URL_CHARS + "/?", 8)
  return s
}

const ATEXT = ALNUM + "!#$%&'*+-/=?^_`{|}~"
/** A domain label: mostly letters and digits with inner hyphens, sometimes 64 long or with a hyphen at an end. */
const label = (r: Rng) =>
  r.chance(0.95) ? chars(r, ALNUM, 1) + (r.chance(0.6) ? chars(r, ALNUM + "-", r.int(r.chance(0.97) ? 10 : 64)) + chars(r, ALNUM, 1) : "") : r.pick(["-a", "a-", "", "a".repeat(64)])

/** An email address: a dot-atom, "@", labels; at and over the lengths of RFC 5321 now and then. */
function emailText(r: Rng): string {
  const local = r.chance(0.97)
    ? Array.from({ length: 1 + r.int(3) }, () => chars(r, ATEXT, 1 + r.int(r.chance(0.95) ? 8 : 40))).join(".")
    : r.pick(["", ".a", "a.", "a..b", '"a b"'])
  const domain = r.chance(0.02) ? Array(4).fill("b".repeat(62)).join(".") + r.pick([".c", ".cd", ".cde"]) : Array.from({ length: 1 + r.int(r.chance(0.97) ? 3 : 8) }, () => label(r)).join(".")
  return `${local}@${domain}`
}

/** A value of one of net's types: its text, a near miss, another type's text, or not that type's shape. */
const netValue = (tag: string, text: (r: Rng) => string) => (r: Rng): string => {
  const k = r.next()
  const s = k < 0.55 ? text(r) : k < 0.9 ? nearText(r, text(r)) : r.pick([ipv4Text, ipv6Text, urlText, emailText])(r)
  if (r.chance(0.94)) return call(r, tag, [quoted(r, s)])
  return r.pick([
    call(r, tag, []),
    call(r, tag, [quoted(r, s), quoted(r, s)]),
    call(r, r.pick(["Uri", "URL", "Ipv", "IP", "Mail"]), [quoted(r, s)]),
    call(r, tag, [r.pick(OTHER_KINDS)]),
    quoted(r, s),
    tag,
  ])
}

// ── generating: costly ───────────────────────────────────────

const plain = (r: Rng): string => r.pick(["A", "A", "A", "B", "B", "C", "Zz", "Nocapitals", "A1", "Aaaa", "Aaaaaaaaaaaaaaa", "A(1)", "None", "1"])
const texts = (r: Rng): string => call(r, "T", [quoted(r, r.pick(["", "1", "12a", "é", "a", "a b", "1234", "a1", "999 -", "x".repeat(r.int(60))]))])

// ── generating: cases ────────────────────────────────────────

const valueFor: Record<string, (r: Rng) => string> = {
  Money: money,
  Currency: currency,
  LatLng: (r) => latLng(r),
  BBox: bbox,
  Uuid: uuid,
  Url: netValue("Url", urlText),
  Email: netValue("Email", emailText),
  Ipv4: netValue("Ipv4", ipv4Text),
  Ipv6: netValue("Ipv6", ipv6Text),
  Ip: netValue("Ip", (r) => (r.chance(0.5) ? ipv4Text(r) : ipv6Text(r))),
  Plain: plain,
  // A decode may take 1,024 steps beside those for its values, so only a long list of the costliest one is near the budget.
  Plains: (r) => `[${(r.chance(0.2) ? Array(100 + r.int(200)).fill("A") : Array.from({ length: r.int(12) }, () => (r.chance(0.8) ? r.pick(["A", "B"]) : plain(r)))).join(", ")}]`,
  Texts: texts,
  Hidden: (r) => `B${chars(r, "ab", r.pick([0, 3, 40, 300, 500]))}${r.pick(["a", "a", "a", "b"])}${chars(r, "ab", 28)}`,
}

function generate(r: Rng, s: Suite): Case {
  const type = r.pick(s.types)
  // Sometimes a value made for the other type of the schema.
  const text = valueFor[r.chance(0.08) ? r.pick(s.types) : type]!(r)
  const padded = r.chance(0.1) ? r.pick(["", " ", "\n", "﻿", "/* c */ "]) + text + r.pick(["", "\n", " // end\n", ","]) : text
  return { type, text: r.chance(0.08) ? mutate(r, padded) : padded }
}

// ── running ──────────────────────────────────────────────────

const runners = [
  { name: "ts", command: ["node", join(root, "fuzz/src/rule-runner-ts.ts")] },
  ...(args.runners?.split(",") ?? []).map((name) => {
    const command = RULE_RUNNERS[name]
    if (command === undefined) throw new Error(`unknown runner ${name}; --runners knows ${Object.keys(RULE_RUNNERS).join(", ")}`)
    return { name, command: command(root) }
  }),
]
// Lean's model first, when given: the others are compared with it.
runners.sort((a, b) => Number(b.name === "lean") - Number(a.name === "lean"))

const hex = (s: string) => Buffer.from(s, "utf8").toString("hex")
/** Cases per batch file: each file of a batch is the schema again with its share of the cases. */
const PER_FILE = 1000

/**
 * Each runner's verdict for each case (rules.md Appendix A: `ok`, `no HEX`, `at PATH HEX`, `err CODE`), the
 * schema in every file of the batch. A runner that leaves a case without a line (it crashed) has `crash` there.
 */
function runAll(s: Suite, schema: string, cases: readonly Case[]): string[][] {
  const dir = join(out, `batch-${s.name}`)
  mkdirSync(dir, { recursive: true })
  const files = Math.ceil(cases.length / PER_FILE)
  const key = (n: number) => String(n).padStart(5, "0")
  for (let n = 0; n < files; n++) {
    writeFileSync(join(dir, `${key(n)}.rules`), schema)
    writeFileSync(join(dir, `${key(n)}.cases`), cases.slice(n * PER_FILE, (n + 1) * PER_FILE).map((c) => `=${c.type} ${hex(c.text)}\n`).join(""))
  }
  const byRunner = runners.map((r) => {
    const p = runProgram(r.name, r.command[0]!, [...r.command.slice(1), dir, String(files)], timeoutFor(cases.length))
    const printed = (p.stdout ?? "").split("\n").filter((l) => l !== "")
    const stray = p.status === 0 ? strayLine(printed) : undefined
    if (stray !== undefined) throw new Error(`${r.name} on ${s.name}: ${stray}`)
    const verdicts = new Map<string, string>()
    for (const line of printed) {
      const m = /^(\d{5}) (\d+) (.*)$/.exec(line)
      if (m) verdicts.set(`${Number(m[1]) * PER_FILE + Number(m[2])}`, saysStepBudget(line) ? "crash (step-budget)" : m[3]!)
      else if (/^\d{5} load err /.test(line)) throw new Error(`${r.name}: the schema ${s.name} doesn't load: ${line}`)
    }
    if (p.status !== 0 && verdicts.size === cases.length) throw new Error(`${r.name} on ${s.name}: every case answered, but ${p.signal ?? `exit ${p.status}`}`)
    return cases.map((_, i) => verdicts.get(String(i)) ?? `crash${p.signal ? ` (${p.signal})` : p.status ? ` (exit ${p.status})` : ""}`)
  })
  return cases.map((_, i) => byRunner.map((vs) => vs[i]!))
}

// ── comparing ────────────────────────────────────────────────

/** The pattern of a case's disagreements with the first runner: which runners, and what they said. Empty when all agree, and none crashed. */
const pattern = (vs: readonly string[]) =>
  vs[0]!.startsWith("crash") ? `${runners[0]!.name}: ${vs[0]}` : vs.slice(1).flatMap((v, i) => (v === vs[0] ? [] : [`${runners[i + 1]!.name}: ${v.split(" ").slice(0, 2).join(" ")}`])).join("; ")

/** A verdict for people: the message as text. */
const show = (v: string) => v.replace(/^(no|at \S+) ([0-9a-f]+)$/, (_, head: string, h: string) => `${head} ${JSON.stringify(Buffer.from(h, "hex").toString("utf8"))}`)

// ── run ──────────────────────────────────────────────────────

const BATCH = 50_000
claimFolder(out)
const KEPT_PER_PATTERN = 3
const suites = SUITES.filter((s) => !args.schemas || args.schemas.split(",").includes(s.name))
console.log(`seed ${seed}: ${count} cases per schema (${suites.map((s) => s.name).join(", ")}) through ${runners.map((r) => r.name).join(", ")}`)
const found: { readonly suite: Suite; readonly case: Case; readonly pattern: string; readonly verdicts: readonly string[] }[] = []
const keptPerPattern = new Map<string, number>()
for (const s of suites) {
  const schema = readFileSync(join(root, s.folder, `${s.name}.schema.haus`), "utf8")
  const rng = new Rng(seed * 31 + s.name.length)
  const stats = new Map(s.types.map((t) => [t, { ok: 0, no: 0, at: 0, err: 0 }]))
  for (let done = 0; done < count; done += BATCH) {
    const cases = Array.from({ length: Math.min(BATCH, count - done) }, () => generate(rng, s))
    runAll(s, schema, cases).forEach((vs, i) => {
      const c = cases[i]!
      const kind = vs[0]!.split(" ")[0] as "ok" | "no" | "at" | "err"
      const st = stats.get(c.type)!
      if (kind in st) st[kind]++
      const want = pattern(vs)
      if (want === "") return
      const n = keptPerPattern.get(want) ?? 0
      if (n >= KEPT_PER_PATTERN) return
      keptPerPattern.set(want, n + 1)
      found.push({ suite: s, case: c, pattern: want, verdicts: vs })
    })
  }
  console.log(`${s.name}:`)
  for (const [t, st] of stats) console.log(`  ${t.padEnd(9)} ${st.ok} accepted, ${st.no} rejected by its rule, ${st.at} by a part's, ${st.err} by the schema or the syntax (by ${runners[0]!.name})`)
}

const report = found.map((f) => `${f.suite.name} =${f.case.type} ${JSON.stringify(f.case.text)}\n  ${f.pattern}\n${f.verdicts.map((v, i) => `  ${runners[i]!.name.padEnd(8)} ${show(v)}`).join("\n")}\n`)
console.log(found.length === 0 ? "no disagreements" : `\n${report.join("\n")}`)
writeFileSync(join(out, "failures.txt"), report.join("\n"))
process.exitCode = found.length ? 1 : 0
