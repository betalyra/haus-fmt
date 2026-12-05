// Rule-language spike: timings (plans/haus-rule-language-design-draft.md, "Spike", stage 3).
// Build typescript/packages/haus first. Run: node spec-spike/bench.mjs
import { readFileSync } from "node:fs"
import { checkStdTime } from "../typescript/packages/haus/dist/index.js"
import { checkRule, loadRules as compileRules } from "../typescript/packages/haus/dist/rules/batch.js"

const source = readFileSync(new URL("time.rules", import.meta.url), "utf8")
const ms = (f) => { const t = performance.now(); const v = f(); return [performance.now() - t, v] }
const fmt = (x) => (x < 0.01 ? x.toFixed(4) : x < 10 ? x.toFixed(2) : x.toFixed(0))

// ── compiling std/time ──
const [cold, first] = ms(() => compileRules(source))
if (!first.ok) throw new Error(first.error.message)
const N = 200
const [warm] = ms(() => { for (let i = 0; i < N; i++) compileRules(source) })
console.log(`compile time.rules: first ${fmt(cold)} ms, then ${fmt(warm / N)} ms per compile (mean of ${N})`)
const rules = first.rules

// ── checking: Instant and Duration, rules vs std-time.ts ──
let seed = 1
const rnd = (n) => { seed = (seed * 1103515245 + 12345) % 2 ** 31; return seed % n }
const pad = (n, w) => String(n).padStart(w, "0")
const instant = () => `${pad(rnd(10000), 4)}-${pad(1 + rnd(12), 2)}-${pad(1 + rnd(28), 2)}T${pad(rnd(24), 2)}:${pad(rnd(60), 2)}:${pad(rnd(60), 2)}${["", ".250", ".123456789"][rnd(3)]}${["Z", "+01:00", "-05:30"][rnd(3)]}`
const duration = () => ["P1Y2M3W4DT5H6M7.5S", `PT${1 + rnd(99)}H${1 + rnd(59)}M`, `P${1 + rnd(400)}D`, "PT0S", `-PT${1 + rnd(9999)}.${rnd(1000)}S`, "PT0.5S", `P${1 + rnd(12)}M`][rnd(7)]
const sample = (gen, bad) => Array.from({ length: 1000 }, (_, i) => (i % 10 === 0 ? bad[i % bad.length] : gen()))
const sets = {
  Instant: sample(instant, ["2026-02-30T10:00:00Z", "2026-11-09T24:00:00Z", "2026-11-09T14:30:00-00:00", "2026-11-09 14:30:00Z"]),
  Duration: sample(duration, ["P", "P1DT", "P01D", "PT1.5H", "P0D", "PT9007199254740992S"]),
}
const ROUNDS = 400
const perCheck = (check, type, xs) => {
  for (let r = 0; r < 50; r++) for (const x of xs) check(type, x) // warm up
  const [t] = ms(() => { for (let r = 0; r < ROUNDS; r++) for (const x of xs) check(type, x) })
  return (t * 1e6) / (ROUNDS * xs.length)
}
for (const [type, xs] of Object.entries(sets)) {
  const agree = xs.every((x) => (checkStdTime(type, x) === undefined) === (checkRule(rules, type, x) === undefined))
  const hand = perCheck(checkStdTime, type, xs)
  const spike = perCheck((t, x) => checkRule(rules, t, x), type, xs)
  console.log(`${type.padEnd(9)} std-time.ts ${fmt(hand)} ns/check, rules ${fmt(spike)} ns/check: ${(spike / hand).toFixed(1)}x (agree: ${agree})`)
}

// ── hostile data: 16 Mi characters against zone ──
const M16 = 16 * 1024 * 1024
for (const [what, s] of [
  ["16 Mi letters", "a".repeat(M16)],
  ["16 Mi, parts of 8", ("abcdefg/").repeat(M16 / 8 - 1) + "abcdefgh"],
  ["16 Mi letters, then !", "a".repeat(M16 - 1) + "!"],
]) {
  const [t, why] = ms(() => checkRule(rules, "TimeZone", s))
  const [h] = ms(() => checkStdTime("TimeZone", s))
  console.log(`TimeZone, ${what}: rules ${fmt(t)} ms (${why === undefined ? "accepted" : "rejected"}), std-time.ts ${fmt(h)} ms`)
}


// ── hostile rules: each limit at its edge (round 2: 1024 positions without captures, 256 with) ──
const T = (pattern, ok, bad, conds = "") =>
  `type T = closed < T String > by "t" where T(s): s is ${pattern}${conds} ok T(${JSON.stringify(ok)}) bad T(${JSON.stringify(bad)})`
const uni = (i) => `"\\u{${(0x100 + i).toString(16)}}"`
const caps32 = Array.from({ length: 32 }, (_, i) => `{c${i}: "x"}`).join(" ")
const doubling = (n) => ["fn f0(x) = x", ...Array.from({ length: n }, (_, i) => `fn f${i + 1}(x) = f${i}(x) + f${i}(x)`)].join("\n")
const disjoint = (n) => Array.from({ length: n }, (_, i) => uni(i)).join(" | ")
/** n alternatives `alnum* "<one character>"`, the first `captured` of them captured: n live positions on every letter. */
const widest = (n, captured) => Array.from({ length: n }, (_, i) => (i < captured ? `{w${i}: alnum* ${uni(i)}}` : `alnum* ${uni(i)}`)).join(" | ")
const counted = `digit*255 "x" digit*255 "y" digit*255 "z" digit*254`
const hostile = {
  "1024 positions, counts at 255": [T(counted, `${"1".repeat(255)}x${"1".repeat(255)}y${"1".repeat(255)}z${"1".repeat(254)}`, "x"), "1".repeat(254) + "x"],
  "32 captures": [T(caps32, "x".repeat(32), "x"), "x".repeat(32)],
  "1024 positions, coprime cycles (260k pairs), no captures": [T('(alnum*255 alnum*254)* "!" | (alnum*255 alnum*255 alnum)* "?" alnum*2', "!", "?"), "a".repeat(509 * 511) + "?ab"],
  "255 positions, coprime cycles (16k pairs), captured": [T('{a: (alnum*127)* "!"} | (alnum*126)* "?"', "!", "!!"), "a".repeat(127 * 126) + "?"],
  "1024 disjoint characters, starred": [T(`(${disjoint(1024)})*`, "", "a"), "Āā".repeat(1000)],
  "256 disjoint characters, starred, captured": [T(`{a: (${disjoint(256)})*}`, "", "a"), "Āā".repeat(1000)],
  "512 live positions, no captures (worst case without captures)": [T(widest(512, 0), "aĀ", "a"), "a".repeat(20000) + "Ā"],
  "128 live positions, 32 captures (worst case with captures)": [T(widest(128, 32), "aĀ", "a"), "a".repeat(20000) + "Ā"],
  "conditions: 4096 nodes": [`${doubling(9)}\n${T("{n: digit*1..9}", "1", "x", ", f9(n) >= 0")}`, "123"],
  "nesting 128": [T(`${"(".repeat(125)}"x"${")".repeat(125)}`, "x", "y"), "x"],
}
for (const [what, [src, input]] of Object.entries(hostile)) {
  const [t, c] = ms(() => compileRules(src))
  if (!c.ok) { console.log(`${what}: ${c.error.code} ${c.error.message} (${fmt(t)} ms)`); continue }
  const runs = Array.from({ length: 5 }, () => ms(() => checkRule(c.rules, "T", input)))
  const [m, why] = runs.reduce((a, b) => (b[0] < a[0] ? b : a))
  console.log(`${what}: compile ${fmt(t)} ms; check of ${input.length} characters ${fmt(m)} ms, best of 5 (${why === undefined ? "accepted" : "rejected"}), ${fmt((m * 1e6) / input.length)} ns/char`)
}
