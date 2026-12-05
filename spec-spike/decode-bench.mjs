// Rule-language spike, round 2: a whole-document decode with today's checks
// (hand-written std/time and official rules) against the same decode with the
// rule interpreter doing them. Generated data only. Build typescript/packages/haus first.
//
//   node spec-spike/decode-bench.mjs [orders]
//
// Configurations, same documents:
//   today        std/time built in (checkStdTime) and the official packages' hand-written rules
//   rules        the time types and the official packages' types from packages whose schemas are
//                spec-spike/*.rules (@rules/time, @rules/money, …), their rules inline, checked by the
//                binding's rule language
//   hand-pkg     @bench/time with checkStdTime as its rules, official rules hand-written:
//                isolates the interpreter from the time types being a package variant
//   shape-only   @bench/time and the official packages shape-only: no rule checked
import { readFileSync } from "node:fs"
import { checkStdTime, OFFICIAL } from "../typescript/packages/haus/dist/index.js"
import { bboxRule, currencyRule, latLngRule, uuidRule } from "../typescript/packages/haus/dist/official.js"
import { Package, Result, Schema, Sources, Type } from "../typescript/packages/haus/dist/haus.js"
import { checkOwn, loadRules } from "../typescript/packages/haus/dist/rules/batch.js"

const ORDERS = Number(process.argv[2] ?? 20000)
const ROUNDS = 7

// ── data ──
let seed = 7
const rnd = (n) => { seed = (seed * 1103515245 + 12345) % 2 ** 31; return seed % n }
const pick = (xs) => xs[rnd(xs.length)]
const pad = (n, w) => String(n).padStart(w, "0")
const hex = (n) => Array.from({ length: n }, () => "0123456789abcdef"[rnd(16)]).join("")
const date = () => `${2020 + rnd(8)}-${pad(1 + rnd(12), 2)}-${pad(1 + rnd(28), 2)}`
const instant = () => `${date()}T${pad(rnd(24), 2)}:${pad(rnd(60), 2)}:${pad(rnd(60), 2)}${pick(["", ".250", ".123456"])}${pick(["Z", "+01:00", "-05:00"])}`
const duration = () => pick([`PT${1 + rnd(48)}H`, `PT${1 + rnd(59)}M${1 + rnd(59)}S`, `P${1 + rnd(30)}D`, `P1DT${1 + rnd(23)}H`])
const money = () => `Money(${rnd(100000) / 100}, ${pick(["EUR", "USD", "CHF", "JPY", "GBP"])})`
const order = (i) => `{ id: ${i}, key: Uuid("${hex(8)}-${hex(4)}-${hex(4)}-${hex(4)}-${hex(12)}"), customer: "customer ${rnd(5000)}", ` +
  `placed: Instant("${instant()}"), due: Date("${date()}"), shipped: ${rnd(2) ? `Some(Instant("${instant()}"))` : "None"}, window: Duration("${duration()}"), ` +
  `total: ${money()}, at: LatLng(${(rnd(18000) - 9000) / 100}, ${(rnd(36000) - 18000) / 100}), express: ${rnd(2) ? "True" : "False"}, ` +
  `items: [${Array.from({ length: 1 + rnd(3) }, () => `{ sku: "SKU-${rnd(99999)}", qty: ${1 + rnd(9)}, price: ${money()} }`).join(", ")}], note: "${pick(["", "leave at the door", "gift"])}" }`
const text = `[${Array.from({ length: ORDERS }, (_, i) => order(i)).join(",\n")}]`

// ── schemas ──
const appSchema = (time, scope = "@haus-fmt") => `import ${scope}/money (Money)
import ${scope}/geo (LatLng)
import ${scope}/uuid (Uuid)
import ${time} (Instant, Date, Duration)
type Item = { sku: String, qty: Int, price: Money }
type Order = { id: Int, key: Uuid, customer: String, placed: Instant, due: Date, shipped: Maybe Instant, window: Duration, total: Money, at: LatLng, express: Bool, items: Array Item, note: String }
type Orders = Array Order`
const ok = (r) => { if (r._tag === "Failure") throw r.failure; return r.success }
const read = (name) => readFileSync(new URL(name, import.meta.url), "utf8")
const benchTime = ok(Package.make({
  manifest: `{ name: "@bench/time", version: "1.0.0", rules: { "Instant": "time", "Date": "time", "Duration": "time" } }`,
  schema: "type Instant = closed < Instant String >\ntype Date = closed < Date String >\ntype Duration = closed < Duration String >",
}))
const compiled = (name) => { const r = loadRules(read(name)); if (!r.ok) throw new Error(r.error.message); return r.rules }
const timeRules = compiled("time.rules")
/** A package whose schema is a spike rules file, its rules inline. */
const ruled = (dir) => ok(Package.make({ manifest: `{ name: "@rules/${dir}", version: "1.0.0" }`, schema: read(`${dir}.rules`) }))
const handTime = ok(Package.withRule(benchTime, "Instant", (v) => (checkStdTime("Instant", v.values[0]) === undefined ? Result.void : Result.fail("not an Instant"))))
const withHand = ["Date", "Duration"].reduce((p, t) => ok(Package.withRule(p, t, (v) => (checkStdTime(t, v.values[0]) === undefined ? Result.void : Result.fail(`not a ${t}`)))), handTime)
const compile = (time, packages, scope) => ok(Schema.compile(packages.reduce((s, p) => Sources.withPackage(s, p), ok(Sources.make("orders.schema.haus", { "orders.schema.haus": appSchema(time, scope) })))))
const configs = {
  today: compile("std/time", []),
  rules: compile("@rules/time", ["time", "money", "geo", "uuid"].map(ruled), "@rules"),
  "hand-pkg": compile("@bench/time", [withHand]),
  "shape-only": compile("@bench/time", [Package.shapeOnly(benchTime), ...["money", "geo", "uuid"].map((d) => Package.shapeOnly(OFFICIAL.get(`@haus-fmt/${d}`)))]),
}
const Orders = Type.make("orders#Orders")

// ── run ──
const decode = (schema) => Schema.decode(schema, Orders)(text)
for (const [name, schema] of Object.entries(configs)) {
  const r = decode(schema)
  if (r._tag === "Failure") throw new Error(`${name}: ${r.failure.message}`)
}
const median = (xs) => [...xs].sort((a, b) => a - b)[xs.length >> 1]
const times = Object.fromEntries(Object.keys(configs).map((n) => [n, []]))
for (let round = 0; round < ROUNDS + 1; round++) {
  for (const [name, schema] of Object.entries(configs)) {
    const t = performance.now()
    decode(schema)
    if (round > 0) times[name].push(performance.now() - t) // round 0 warms up
  }
}
const m = Object.fromEntries(Object.entries(times).map(([n, xs]) => [n, median(xs)]))
console.log(`${ORDERS} orders, ${(text.length / 1e6).toFixed(1)} MB; median of ${ROUNDS} decodes (parse + decode + checks):`)
for (const [n, t] of Object.entries(m)) console.log(`  ${n.padEnd(11)} ${t.toFixed(0)} ms  ${((t / ORDERS) * 1000).toFixed(2)} µs/order`)
const pct = (a, b) => `${(((a - b) / b) * 100).toFixed(1)}%`
console.log(`rules vs today: ${pct(m.rules, m.today)}; rules vs hand-pkg: ${pct(m.rules, m["hand-pkg"])}`)
console.log(`share of decode spent on rule checks: today ≈ ${(((m.today - m["shape-only"]) / m.today) * 100).toFixed(1)}% (` +
  `hand-pkg ${(((m["hand-pkg"] - m["shape-only"]) / m["hand-pkg"]) * 100).toFixed(1)}%), rules ${(((m.rules - m["shape-only"]) / m.rules) * 100).toFixed(1)}%`)

// ── per type: one own rule on a decoded value, interpreter against hand-written ──
const [uuidRules, moneyRules, geoRules] = [compiled("uuid.rules"), compiled("money.rules"), compiled("geo.rules")]
const perType = [
  ["Uuid", (v) => checkOwn(uuidRules, "Uuid", v), uuidRule, { _tag: "Uuid", values: ["0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"] }],
  ["Currency", (v) => checkOwn(moneyRules, "Currency", v), currencyRule, "EUR"],
  ["LatLng", (v) => checkOwn(geoRules, "LatLng", v), latLngRule, { _tag: "LatLng", values: [38.7223, -9.1393] }],
  ["BBox", (v) => checkOwn(geoRules, "BBox", v), bboxRule, { _tag: "BBox", values: [{ _tag: "LatLng", values: [1, 2] }, { _tag: "LatLng", values: [3, 4] }] }],
  ["Instant", (v) => checkOwn(timeRules, "Instant", v), (v) => checkStdTime("Instant", v.values[0]), { _tag: "Instant", values: ["2026-11-09T14:30:00.250+01:00"] }],
  ["Date", (v) => checkOwn(timeRules, "Date", v), (v) => checkStdTime("Date", v.values[0]), { _tag: "Date", values: ["2026-11-09"] }],
  ["Duration", (v) => checkOwn(timeRules, "Duration", v), (v) => checkStdTime("Duration", v.values[0]), { _tag: "Duration", values: ["P1DT12H"] }],
]
/** ns per check: 1e6 checks after 2e5 to warm up. */
const nsPer = (f, v) => {
  for (let i = 0; i < 2e5; i++) f(v)
  const t = performance.now()
  for (let i = 0; i < 1e6; i++) f(v)
  return performance.now() - t
}
console.log("one own rule, ns per check: interpreter / hand-written")
for (const [name, spike, hand, v] of perType) console.log(`  ${name.padEnd(9)} ${nsPer(spike, v).toFixed(0)} / ${nsPer(hand, v).toFixed(0)}`)
