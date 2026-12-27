/**
 * Differential testing of `check` / `all-errors` mode (spec §14, "Every error"):
 * generated documents and streams are checked against the schema suite's types,
 * fuzz/schema, test-suite/stream/typed and test-suite/rules/schemas by every
 * binding that implements a data checker (TypeScript, Rust, Go, Zig, OCaml, Blood).
 *
 * Every runner must agree on:
 * - the multiset of `(kind, code, place)` for `error` and `hint` issues (no order,
 *   spec §14 `schema.check.all-errors-no-order`),
 * - `(code, line, column)` for `syntax` errors (except `invalid-utf8`, compared by
 *   code only, spec §8), and
 * - consistency between `all` and `first` modes on every runner (`first` has 0
 *   errors iff `all` has 0 errors, at most 1 error, and every issue `first` reports
 *   is contained in `all`'s multiset).
 *
 *   node fuzz/src/main.ts --all-errors [--count N] [--seed S] [--out DIR] [--runners typescript,rust,go,zig,ocaml,blood]
 */
import { mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { parseArgs } from "node:util"
import {
  arr, bytes as bytesVal, canonical, checkText, num, parseAll, parseSchemaFile, rec, str, variant,
  type CheckIssue, type SchemaFile, type Value,
} from "../../typescript/packages/haus/dist/index.js"
import { Rng } from "./generate.ts"
import { caseRecord, Generator, onlyNamed, type Env, type RecordPayload, type Type } from "./schema-gen.ts"
import { schemaTexts } from "./schema-runners.ts"
import { runProgram, timeoutFor } from "./spawn.ts"
import { STEP_BUDGET } from "./step-budget.ts"

const root = new URL("../..", import.meta.url).pathname
const SCHEMA_DIRS = [
  join(root, "test-suite/schema"),
  join(root, "fuzz/schema"),
  join(root, "test-suite/stream"),
  join(root, "test-suite/rules/schemas"),
]
const ALL_RUNNERS = ["typescript", "rust", "go", "zig", "ocaml", "blood"] as const
/** Spec §14 minimum cap for errors and hints (OCaml caps at 100; TS/Rust/Go/Zig/Blood at 200). */
const MIN_CAP = 100

export interface Issue {
  readonly kind: "error" | "hint" | "syntax"
  readonly code: string
  readonly place: string
  readonly line: number
  readonly column: number
}

export type Outcome =
  | { readonly kind: "ok"; readonly issues: readonly Issue[] }
  | { readonly kind: "crash"; readonly reason: string }

export interface AllErrorsCase {
  readonly suite: string
  readonly type: string
  readonly mode: "all" | "first"
  readonly bytes: Uint8Array
}

export interface AllErrorsRunner {
  readonly name: string
  run(file: string, cases: readonly AllErrorsCase[]): Outcome[]
}

export const caseLine = (c: AllErrorsCase): string =>
  `${c.suite} ${c.type} ${c.mode} ${Buffer.from(c.bytes).toString("hex")}`

// ── UTF-8 to JS string for TypeScript's checkText ────────────

const utf8Width = (b: number): number =>
  b < 0x80 ? 1 : b >= 0xc2 && b <= 0xdf ? 2 : b >= 0xe0 && b <= 0xef ? 3 : b >= 0xf0 && b <= 0xf4 ? 4 : 0
const strictUtf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })
const decodeUtf8 = (b: Uint8Array): string | undefined => {
  try {
    return strictUtf8.decode(b)
  } catch {
    return undefined
  }
}

/**
 * Raw bytes as a JS string for TypeScript's `checkText` (matching
 * `test-suite/check/cases.haus`): each byte not part of a well-formed UTF-8
 * sequence becomes an unpaired surrogate (U+DC00 + byte), rejected as `invalid-utf8`.
 */
export function hostText(raw: Uint8Array): string {
  const whole = decodeUtf8(raw)
  if (whole !== undefined) return whole
  let out = ""
  for (let i = 0; i < raw.length; ) {
    const n = utf8Width(raw[i]!)
    const ch = n > 0 && i + n <= raw.length ? decodeUtf8(raw.subarray(i, i + n)) : undefined
    out += ch ?? String.fromCharCode(0xdc00 + raw[i]!)
    i += ch === undefined ? 1 : n
  }
  return out
}

const toIssue = (i: CheckIssue): Issue =>
  i.path === undefined
    ? { kind: "syntax", code: i.code, place: "", line: i.line ?? 0, column: i.column ?? 0 }
    : { kind: i.severity === "hint" ? "hint" : "error", code: i.code, place: i.path, line: 0, column: 0 }

// ── runners ──────────────────────────────────────────────────

export function parseOutcome(line: string): Outcome {
  if (!line.startsWith("ok ")) return { kind: "crash", reason: line.slice(0, 300) }
  try {
    const parsed = JSON.parse(line.slice(3))
    if (!Array.isArray(parsed)) return { kind: "crash", reason: `not a JSON array: ${line.slice(0, 200)}` }
    const issues: Issue[] = parsed.map((x: any) => ({
      kind: x.kind,
      code: String(x.code),
      place: String(x.place ?? ""),
      line: Number(x.line ?? 0),
      column: Number(x.column ?? 0),
    }))
    return { kind: "ok", issues }
  } catch (e) {
    return { kind: "crash", reason: `invalid JSON (${(e as Error).message}): ${line.slice(0, 200)}` }
  }
}

/** An outcome as it is judged: an issue `step-budget` is a crash. */
export const judged = (o: Outcome): Outcome =>
  o.kind === "ok" && o.issues.some((i) => i.code === STEP_BUDGET) ? { kind: "crash", reason: `CRASH: ${STEP_BUDGET}, a mistake in the binding` } : o

function external(name: string, program: string, args: readonly string[]): AllErrorsRunner {
  const runRange = (file: string, cases: readonly AllErrorsCase[]): Outcome[] => {
    const part = `${file}.${name}`
    writeFileSync(part, cases.map((c) => caseLine(c) + "\n").join(""))
    const p = runProgram(name, program, [...args, part], timeoutFor(cases.length))
    const lines = (p.stdout ?? "").split("\n").filter((l) => l !== "")
    if (p.status === 0 && lines.length === cases.length) return lines.map(parseOutcome)
    if (cases.length === 1) {
      const why = p.error ? String(p.error) : p.signal ? `signal ${p.signal}` : `exit ${p.status}, ${lines.length} lines`
      return [{ kind: "crash", reason: `CRASH (${why}): ${(p.stderr ?? "").trim().split("\n").slice(0, 3).join(" ").slice(0, 300)}` }]
    }
    const mid = cases.length >> 1
    return [...runRange(file, cases.slice(0, mid)), ...runRange(file, cases.slice(mid))]
  }
  return { name, run: runRange }
}

function typescriptRunner(files: ReadonlyMap<string, SchemaFile>): AllErrorsRunner {
  return {
    name: "typescript",
    run: (_file, cases) =>
      cases.map((c): Outcome => {
        const schema = files.get(c.suite)
        if (!schema) return { kind: "crash", reason: `CRASH: no schema ${c.suite}` }
        try {
          const report = checkText(schema, c.type, hostText(c.bytes), { first: c.mode === "first" })
          return { kind: "ok", issues: report.issues.map(toIssue) }
        } catch (e) {
          return { kind: "crash", reason: `CRASH: ${e instanceof Error ? `${e.name}: ${e.message}` : String(e)}`.slice(0, 300) }
        }
      }),
  }
}

function makeRunner(name: string, files: ReadonlyMap<string, SchemaFile>): AllErrorsRunner {
  switch (name) {
    case "typescript": return typescriptRunner(files)
    case "rust": return external("rust", join(root, "fuzz/schema-rust/target/release/check_runner"), ["--all-errors"])
    case "go": return external("go", join(root, "fuzz/.build/go-runner"), ["--all-errors"])
    case "zig": return external("zig", join(root, "zig/zig-out/bin/zig-runner"), ["--all-errors"])
    case "ocaml": return external("ocaml", join(root, "ocaml/_build/default/fuzz/runner.exe"), ["--all-errors"])
    case "blood": return external("blood", join(root, "fuzz/.build/blood-runner"), ["--all-errors"])
    default: throw new Error(`unknown runner ${name} (${ALL_RUNNERS.join(", ")})`)
  }
}

// ── comparing issues ─────────────────────────────────────────

/**
 * Canonical comparison key for one issue:
 * - `syntax`: `invalid-utf8` by code only (spec §8); others by `(code, line, column)`.
 * - `error` / `hint`: `(kind, code, place)` (no order, spec §14).
 */
export function issueKey(i: Issue): string {
  if (i.kind === "syntax") return i.code === "invalid-utf8" ? "syntax invalid-utf8" : `syntax ${i.code} ${i.line}:${i.column}`
  return `${i.kind} ${i.code} ${i.place}`
}

const isError = (i: Issue): boolean => i.kind === "error" || i.kind === "syntax"

/** Sorted multiset of issue keys. */
export const multiset = (issues: readonly Issue[]): string[] => issues.map(issueKey).sort()

function counts(keys: readonly string[]): Map<string, number> {
  const m = new Map<string, number>()
  for (const k of keys) m.set(k, (m.get(k) ?? 0) + 1)
  return m
}

/** Whether multiset `sub` is a sub-multiset of `sup`. */
function isSubMultiset(sub: readonly string[], sup: readonly string[]): boolean {
  const a = counts(sub)
  const b = counts(sup)
  for (const [k, n] of a) if ((b.get(k) ?? 0) < n) return false
  return true
}

function sameMultiset(a: readonly string[], b: readonly string[]): boolean {
  if (a.length !== b.length) return false
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false
  return true
}

/**
 * Whether runner outcome `o` agrees with `ref` in `all` mode.
 * When both are below `MIN_CAP` errors and `MIN_CAP` hints, their multisets must
 * match identically. If either hits the spec-permitted 100-item cap, both must
 * reach at least `MIN_CAP` for that category and the capped side must be a
 * sub-multiset of the other.
 */
export function allAgrees(ref: Outcome, o: Outcome): boolean {
  if (ref.kind === "crash" || o.kind === "crash") return false
  const refErrs = ref.issues.filter(isError)
  const oErrs = o.issues.filter(isError)
  const refHints = ref.issues.filter((i) => i.kind === "hint")
  const oHints = o.issues.filter((i) => i.kind === "hint")
  if (refErrs.length < MIN_CAP && oErrs.length < MIN_CAP && refHints.length < MIN_CAP && oHints.length < MIN_CAP) {
    return sameMultiset(multiset(ref.issues), multiset(o.issues))
  }
  const refCapped = refErrs.length >= MIN_CAP || refHints.length >= MIN_CAP
  const oCapped = oErrs.length >= MIN_CAP || oHints.length >= MIN_CAP
  if (refCapped !== oCapped) return false
  const refKeys = multiset(ref.issues)
  const oKeys = multiset(o.issues)
  return isSubMultiset(oKeys, refKeys) || isSubMultiset(refKeys, oKeys)
}

/**
 * Whether a runner's `first`-mode outcome agrees with its own `all`-mode outcome:
 * - `first` has 0 errors iff `all` has 0 errors,
 * - `first` reports at most 1 error,
 * - every error/hint in `first` appears in `all` (as a sub-multiset),
 * - when there are no errors (and hints < MIN_CAP), `first` reports the exact same hints as `all`.
 */
export function firstConsistent(all: Outcome, first: Outcome): string | undefined {
  if (all.kind === "crash") return `all crashed: ${all.reason}`
  if (first.kind === "crash") return `first crashed: ${first.reason}`
  const allErrs = all.issues.filter(isError)
  const firstErrs = first.issues.filter(isError)
  if (allErrs.length === 0) {
    if (firstErrs.length !== 0) return `all had 0 errors, first had ${firstErrs.length}`
    if (all.issues.length < MIN_CAP && !sameMultiset(multiset(all.issues), multiset(first.issues))) {
      return "all had 0 errors, but first hints differ from all hints"
    }
    return undefined
  }
  if (firstErrs.length === 0) return `all had ${allErrs.length} error(s), first had 0`
  if (firstErrs.length > 1) return `first reported ${firstErrs.length} errors`
  const allErrKeys = multiset(allErrs)
  const firstErrKeys = multiset(firstErrs)
  if (!isSubMultiset(firstErrKeys, allErrKeys)) {
    // Only possible legitimately if `all` hit its error cap before the error `first` found (different order).
    if (allErrs.length < MIN_CAP) return `first error ${firstErrKeys[0]} not in all errors`
  }
  const allHintKeys = multiset(all.issues.filter((i) => i.kind === "hint"))
  const firstHintKeys = multiset(first.issues.filter((i) => i.kind === "hint"))
  if (!isSubMultiset(firstHintKeys, allHintKeys) && allHintKeys.length < MIN_CAP) {
    return "first reported a hint not in all"
  }
  return undefined
}

// ── schema resolution (including Stream types) ───────────────

interface Entry {
  readonly suite: string
  readonly type: string
  readonly stream: boolean
  readonly itemType: Type
  readonly hasSecret: boolean
  readonly hasDeprecated: boolean
  readonly hasRule: boolean
  readonly hasTime: boolean
}

function resolveSchema(file: SchemaFile): { env: Env; entries: Omit<Entry, "suite">[] } {
  const defs = new Map<string, Type>()
  const pending: any[] = []
  const ref = (inst: any): Type => {
    if (!defs.has(inst.key)) {
      defs.set(inst.key, { builtin: "Any" }) // placeholder until popped
      pending.push(inst)
    }
    return { ref: inst.key }
  }
  const writing = new Set<any>()
  const convertRecord = (r: any) => ({
    closed: Boolean(r.closed),
    fields: r.fields.map((f: any) => ({ key: f.key, optional: Boolean(f.optional), type: convert(f.type) })),
  })
  const convertPayload = (p: any): "none" | RecordPayload | { readonly positional: readonly Type[] } => {
    if (p.kind === "none") return "none"
    if (p.kind !== "record") return { positional: p.items.map(convert) }
    if (p.named === undefined) return { record: convertRecord(p.record) }
    if (writing.has(p.record)) return { named: convert(p.named) }
    writing.add(p.record)
    const r = convertRecord(p.record)
    writing.delete(p.record)
    return { record: r, named: convert(p.named) }
  }
  const convert = (t: any): Type => {
    switch (t.kind) {
      case "builtin": return { builtin: t.name }
      case "std": return { time: t.name }
      case "array": return { array: convert(t.item) }
      case "map": return { map: convert(t.value) }
      case "maybe": return { maybe: convert(t.item) }
      case "secret": return { secret: convert(t.item) }
      case "record": return { record: convertRecord(t) }
      case "variant":
        return { variant: { closed: !t.open, cases: t.cases.map((c: any) => ({ tag: c.tag, payload: convertPayload(c.payload) })) } }
      case "ref": return ref(t.instance)
      default: throw new Error(`unexpected type kind ${t.kind}`)
    }
  }

  const topDefs: { name: string; stream: boolean; itemType: Type }[] = []
  for (const d of file.definitions) {
    if (d.params.length > 0) continue
    if (d.template.stream) {
      topDefs.push({ name: d.name, stream: true, itemType: convert(d.template.body) })
    } else {
      ref(d.template)
      topDefs.push({ name: d.name, stream: false, itemType: { ref: d.template.key } })
    }
  }
  while (pending.length > 0) {
    const inst = pending.shift()
    defs.set(inst.key, convert(inst.body))
  }

  const rawText = file.definitions.map((d: any) => d.name).join(" ")
  const hasAnyRule = file.definitions.some((d: any) => d.rule !== undefined)
  const hasAnyDep = (inst: any, seen = new Set<string>(), seenNodes = new Set<any>()): boolean => {
    if (seen.has(inst.key)) return false
    seen.add(inst.key)
    const walk = (t: any): boolean => {
      if (seenNodes.has(t)) return false
      seenNodes.add(t)
      if (t.kind === "record") {
        return t.fields.some((f: any) => f.attributes?.some((a: any) => a.name === "deprecated") || walk(f.type))
      }
      if (t.kind === "variant") {
        return t.cases.some((c: any) =>
          c.attributes?.some((a: any) => a.name === "deprecated") ||
          (c.payload.kind === "record" && walk(c.payload.record)) ||
          (c.payload.kind === "positional" && c.payload.items.some(walk)),
        )
      }
      if (t.kind === "array" || t.kind === "maybe" || t.kind === "secret") return walk(t.item)
      if (t.kind === "map") return walk(t.value)
      if (t.kind === "ref") return hasAnyDep(t.instance, seen, seenNodes)
      return false
    }
    return walk(inst.body)
  }

  const contains = (t: Type, pred: (x: Type) => boolean, seen = new Set<string>()): boolean => {
    if (pred(t)) return true
    if ("ref" in t) {
      if (seen.has(t.ref)) return false
      seen.add(t.ref)
      return contains(defs.get(t.ref)!, pred, seen)
    }
    if ("array" in t) return contains(t.array, pred, seen)
    if ("map" in t) return contains(t.map, pred, seen)
    if ("maybe" in t) return contains(t.maybe, pred, seen)
    if ("secret" in t) return contains(t.secret, pred, seen)
    if ("record" in t) return t.record.fields.some((f) => contains(f.type, pred, seen))
    if ("variant" in t) {
      return t.variant.cases.some(({ payload: p }) =>
        p === "none" ? false
        : "positional" in p ? p.positional.some((x) => contains(x, pred, seen))
        : onlyNamed(p) ? contains(p.named, pred, seen)
        : p.record.fields.some((f) => contains(f.type, pred, seen)))
    }
    return false
  }

  void rawText
  const entries = topDefs.map((td) => {
    const def = file.definition(td.name)!
    return {
      type: td.name,
      stream: td.stream,
      itemType: td.itemType,
      hasSecret: contains(td.itemType, (x) => "secret" in x),
      hasDeprecated: hasAnyDep(def.template),
      hasRule: hasAnyRule,
      hasTime: contains(td.itemType, (x) => "time" in x),
    }
  })
  return { env: defs, entries }
}

// ── value generation ─────────────────────────────────────────

const enc = new TextEncoder()
const toBytes = (s: string): Uint8Array => enc.encode(s)
const concat = (a: Uint8Array, b: Uint8Array): Uint8Array => {
  const out = new Uint8Array(a.length + b.length)
  out.set(a)
  out.set(b, a.length)
  return out
}

/** Valid and near-miss inputs specifically targeting ruled types (geo, money, net, std-uuid). */
function ruledValue(rng: Rng, suite: string, type: string, gen: Generator, miss: number): string {
  if (suite === "std-uuid" && type === "Uuid") {
    return rng.pick([
      'Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")',
      'Uuid("00000000-0000-0000-0000-000000000000")',
      'Uuid("ffffffff-ffff-ffff-ffff-ffffffffffff")',
      'Uuid("0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57")', // uppercase -> rule-rejected
      'Uuid("not-a-uuid")',                            // rule-rejected
      'Uuid("")',                                      // rule-rejected
      'Uuid(123)',                                     // type-mismatch at $[0], rule suppressed!
      'Uuid("a", "b")',                                // wrong-payload
      'Other("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")', // unknown-tag
      '"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"',        // type-mismatch
    ])
  }
  if (suite === "geo") {
    const lat = () => rng.pick(["38.7223", "0", "-0", "90", "-90", "90.00000000000000001", "91", "-90.1", "NaN", "Infinity", '"bad"', "True"])
    const lng = () => rng.pick(["-9.1393", "0", "180", "-180", "181", "-180.5", "NaN", "NegInfinity", '"x"'])
    const pt = () =>
      rng.chance(0.85) ? `LatLng(${lat()}, ${lng()})` : rng.pick(["LatLng(1)", "LatLng()", "Other(0, 0)", "{ lat: 0 }"])
    if (type === "LatLng") return pt()
    if (type === "BBox") {
      // Mix of valid boxes, inverted boxes (both parts valid -> BBox rule-rejected), and boxes with 1 or 2 bad LatLngs (outer rule suppressed!).
      return rng.pick([
        "BBox(LatLng(38.69, -9.23), LatLng(38.80, -9.09))",
        "BBox(LatLng(10, 0), LatLng(0, 1))",       // both parts valid, BBox rule fails
        "BBox(LatLng(91, 0), LatLng(0, 1))",       // $[0] rule-rejected, BBox rule suppressed
        "BBox(LatLng(10, 0), LatLng(-95, 200))",   // $[1] rule-rejected, BBox rule suppressed
        "BBox(LatLng(91, 0), LatLng(92, 0))",      // both $[0] and $[1] rule-rejected, BBox rule suppressed
        'BBox(LatLng("a", "b"), LatLng(91, 0))',   // multi-error: $[0][0], $[0][1] type-mismatch, $[1] rule-rejected
        `BBox(${pt()}, ${pt()})`,
        "BBox(1, 2)",
      ])
    }
  }
  if (suite === "money") {
    const cur = () => rng.pick(["EUR", "USD", "BTC", "Eur", "EURO", "E1R", "CHF(1)", '"EUR"', "123"])
    const amt = () => rng.pick(["19.99", "0", "-5.50", "1e2", '"19.99"', "NaN", "True"])
    if (type === "Currency") return cur()
    if (type === "Money") return rng.chance(0.85) ? `Money(${amt()}, ${cur()})` : gen.value(rng, { ref: type }, { miss, maxDepth: 2, deep: 0 })
  }
  if (suite === "net") {
    const samples: Record<string, readonly string[]> = {
      Ipv4: ['Ipv4("192.0.2.1")', 'Ipv4("256.0.0.1")', 'Ipv4("01.2.3.4")', 'Ipv4("")', "Ipv4(1)", "Other"],
      Ipv6: ['Ipv6("2001:db8::1")', 'Ipv6("::1")', 'Ipv6("2001:db8::ff00::1")', 'Ipv6("fe80::1%eth0")', "Ipv6(0)"],
      Ip: ['Ip("192.0.2.1")', 'Ip("::1")', 'Ip("localhost")', 'Ip("256.0.0.1")', "Ip(1, 2)"],
      Url: ['Url("https://example.org/a?b=1#c")', 'Url("//relative")', 'Url("https://exa mple.org")', 'Url("")', "Url(True)"],
      Email: ['Email("jan@example.org")', 'Email("jan@localhost")', 'Email("jan@-bad.org")', 'Email("j..an@x.org")', 'Email("")', "Email(42)"],
    }
    const list = samples[type]
    if (list && rng.chance(0.85)) return rng.pick(list)
  }
  return gen.value(rng, { ref: type }, { miss, maxDepth: 3, deep: 0 })
}

/**
 * Sometimes introduce multiple errors into a parsed record/array/variant value:
 * drops several required fields, inserts wrong-typed values into several slots,
 * and adds extra keys (triggering multiple `missing-field`, `type-mismatch`,
 * `unknown-field` / `unlisted-field` in one check).
 */
function multiErrorText(rng: Rng, gen: Generator, type: Type, miss: number): string {
  const base = gen.value(rng, type, { miss, maxDepth: 3, deep: 0 })
  // Occasionally produce empty record `{}` to hit multiple missing-field errors at once.
  if (rng.chance(0.12)) {
    try {
      const vs = parseAll(base)
      if (vs.length === 1 && vs[0]!.kind === "record" && vs[0]!.fields.size >= 2) {
        return rng.pick(["{}", '{ extra1: 1, extra2: "x" }'])
      }
    } catch {}
  }
  return base
}

/** Generate raw bytes for one case (single document or Stream). */
function generateCase(
  rng: Rng,
  entries: readonly Entry[],
  pools: {
    readonly secrets: readonly Entry[]
    readonly ruled: readonly Entry[]
    readonly streams: readonly Entry[]
    readonly deprecated: readonly Entry[]
  },
  generators: ReadonlyMap<string, Generator>,
): AllErrorsCase {
  const pick = rng.next()
  let entry: Entry
  let category: "valid" | "single" | "multi" | "secret" | "ruled" | "stream"
  if (pick < 0.14) {
    entry = rng.pick(entries)
    category = "valid"
  } else if (pick < 0.34) {
    entry = rng.pick(entries)
    category = "single"
  } else if (pick < 0.64) {
    entry = rng.pick(entries)
    category = "multi"
  } else if (pick < 0.74 && pools.secrets.length > 0) {
    entry = rng.pick(pools.secrets)
    category = "secret"
  } else if (pick < 0.90 && (pools.ruled.length > 0 || pools.deprecated.length > 0)) {
    entry = rng.chance(0.75) && pools.ruled.length > 0 ? rng.pick(pools.ruled) : rng.pick(pools.deprecated)
    category = "ruled"
  } else if (pools.streams.length > 0) {
    entry = rng.pick(pools.streams)
    category = "stream"
  } else {
    entry = rng.pick(entries)
    category = "multi"
  }

  const gen = generators.get(entry.suite)!
  const miss =
    category === "valid" ? 0
    : category === "single" ? rng.pick([0.05, 0.1])
    : rng.pick([0.15, 0.25, 0.35, 0.4])

  if (entry.stream) {
    // Generate 0 to 6 stream items, with valid items, failing items, hints, and occasional trailing syntax/UTF-8 error.
    const n = rng.pick([0, 1, 2, 3, 4, 5, 6])
    const items: string[] = []
    for (let i = 0; i < n; i++) {
      const itemMiss = rng.chance(0.35) ? 0 : miss
      items.push(multiErrorText(rng, gen, entry.itemType, itemMiss))
    }
    const trailing = rng.chance(0.5) ? "," : ""
    const joined = items.length === 0 ? "" : items.join(",\n") + trailing
    const tail = rng.next()
    if (tail < 0.10) {
      // Unambiguous trailing syntax error after the items.
      const prefix = items.length === 0 ? "" : items.join(",\n") + ",\n"
      const bad = rng.pick(['"ok" "oops"', "[1, 2", "{ a: 1", ","])
      return { suite: entry.suite, type: entry.type, mode: "all", bytes: toBytes(prefix + bad) }
    }
    if (tail < 0.16) {
      // Invalid UTF-8 byte in a trailing item, comment, or first item (spec §14).
      const prefix = items.length === 0 ? "" : items.join(",\n") + ",\n"
      const badBytes = rng.pick([
        Uint8Array.from([0x22, 0xff, 0x22]),                                     // "<FF>"
        Uint8Array.from([0x2f, 0x2a, 0x20, 0xff, 0x20, 0x2a, 0x2f, 0x20, 0x31]), // /* <FF> */ 1
      ])
      return {
        suite: entry.suite,
        type: entry.type,
        mode: "all",
        bytes: rng.chance(0.25) ? concat(badBytes, toBytes(",\n1")) : concat(toBytes(prefix), badBytes),
      }
    }
    return { suite: entry.suite, type: entry.type, mode: "all", bytes: toBytes(joined) }
  }

  // Non-stream document edge cases: empty input, two values (`not-one-value`), or invalid UTF-8 / syntax error.
  if (category !== "valid" && rng.chance(0.04)) {
    const kind = rng.int(4)
    if (kind === 0) return { suite: entry.suite, type: entry.type, mode: "all", bytes: new Uint8Array(0) }
    if (kind === 1) {
      const a = gen.value(rng, entry.itemType, { miss: 0, maxDepth: 2, deep: 0 })
      const b = gen.value(rng, entry.itemType, { miss: 0, maxDepth: 2, deep: 0 })
      return { suite: entry.suite, type: entry.type, mode: "all", bytes: toBytes(`${a}, ${b}`) }
    }
    if (kind === 2) return { suite: entry.suite, type: entry.type, mode: "all", bytes: Uint8Array.from([0x5b, 0x31, 0x2c, 0x20, 0x22, 0xff, 0x22, 0x5d]) }
    return { suite: entry.suite, type: entry.type, mode: "all", bytes: toBytes("{ a: [1, 2 }") }
  }

  const text =
    category === "ruled" && entry.hasRule
      ? ruledValue(rng, entry.suite, entry.type, gen, miss)
      : multiErrorText(rng, gen, entry.itemType, miss)

  return { suite: entry.suite, type: entry.type, mode: "all", bytes: toBytes(text) }
}

// ── shrinking ────────────────────────────────────────────────

function* smaller(v: Value): IterableIterator<Value> {
  switch (v.kind) {
    case "string": {
      const cs = [...v.value]
      if (cs.length > 0) {
        yield str("")
        yield str(cs.slice(0, cs.length >> 1).join(""))
        yield str(cs.slice(cs.length >> 1).join(""))
        for (let i = 0; i < cs.length && i < 30; i++) yield str([...cs.slice(0, i), ...cs.slice(i + 1)].join(""))
      }
      return
    }
    case "bytes":
      if (v.bytes.length > 0) {
        yield bytesVal(v.bytes.subarray(0, v.bytes.length >> 1))
        yield bytesVal(v.bytes.subarray(1))
      }
      return
    case "number":
      if (v.text !== "0") yield num("0")
      if (v.text.length > 1) yield num("1")
      return
    case "array":
      yield* v.items
      for (let i = 0; i < v.items.length; i++) yield arr(v.items.filter((_, j) => j !== i))
      for (let i = 0; i < v.items.length; i++) for (const x of smaller(v.items[i]!)) yield arr(v.items.map((y, j) => (j === i ? x : y)))
      return
    case "record": {
      const fs = [...v.fields]
      yield* v.fields.values()
      for (const [k] of fs) yield rec(fs.filter(([j]) => j !== k))
      for (const [k, x] of fs) for (const y of smaller(x)) yield rec(fs.map(([j, z]) => [j, j === k ? y : z] as const))
      return
    }
    case "variant":
      yield* v.args
      for (let i = 0; i < v.args.length; i++) yield variant(v.tag, v.args.filter((_, j) => j !== i))
      for (let i = 0; i < v.args.length; i++) for (const x of smaller(v.args[i]!)) yield variant(v.tag, v.args.map((y, j) => (j === i ? x : y)))
  }
}

export function shrinkCase(
  c: AllErrorsCase,
  targetPattern: string,
  patterns: (cs: readonly AllErrorsCase[]) => string[],
): AllErrorsCase {
  const withBytes = (b: Uint8Array): AllErrorsCase => ({ ...c, bytes: b })
  const text = decodeUtf8(c.bytes)
  let value: Value | undefined
  if (text !== undefined) {
    try {
      const vs = parseAll(text)
      if (vs.length === 1) value = vs[0]
    } catch {}
  }
  if (value && patterns([withBytes(toBytes(canonical(value)))])[0] === targetPattern) {
    for (let round = 0; round < 150; round++) {
      const seen = new Set<string>()
      const candidates = [...smaller(value)]
        .map(canonical)
        .filter((t) => !seen.has(t) && seen.add(t))
        .sort((x, y) => x.length - y.length)
        .slice(0, 300)
      if (candidates.length === 0) break
      const ps = patterns(candidates.map((t) => withBytes(toBytes(t))))
      const idx = ps.findIndex((q) => q === targetPattern)
      if (idx < 0) break
      value = parseAll(candidates[idx]!)[0]!
    }
    return withBytes(toBytes(canonical(value)))
  }
  // Byte-level delta debugging (handles streams, syntax errors, invalid UTF-8).
  let best = c.bytes
  let size = Math.max(1, best.length >> 1)
  for (let round = 0; round < 300 && best.length > 1; round++) {
    const candidates: AllErrorsCase[] = []
    for (let at = 0; at < best.length; at += size) {
      candidates.push(withBytes(Uint8Array.from([...best.subarray(0, at), ...best.subarray(at + size)])))
    }
    const idx = patterns(candidates).findIndex((q) => q === targetPattern)
    if (idx >= 0) best = candidates[idx]!.bytes
    else if (size > 1) size >>= 1
    else break
  }
  return withBytes(best)
}

// ── main entry ───────────────────────────────────────────────

function formatOutcome(o: Outcome): string {
  if (o.kind === "crash") return `crash ${o.reason}`
  if (o.issues.length === 0) return "ok []"
  return `ok [${multiset(o.issues).join(", ")}]`
}

export async function run(argv: readonly string[]): Promise<number> {
  const { values: args } = parseArgs({
    args: [...argv],
    options: {
      count: { type: "string", default: "2000" },
      seed: { type: "string", default: String(Date.now() % 1_000_000) },
      out: { type: "string", default: "fuzz/.out/all-errors" },
      runners: { type: "string", default: ALL_RUNNERS.join(",") },
      batch: { type: "string", default: "1000" },
      "all-errors": { type: "boolean", default: false }, // from main.ts
    },
  })
  const count = Number(args.count)
  const seed = Number(args.seed)
  const out = args.out!
  const batchSize = Number(args.batch)
  mkdirSync(out, { recursive: true })

  // ── load schemas & build generators ────────────────────────
  const texts = schemaTexts(SCHEMA_DIRS)
  const files = new Map<string, SchemaFile>()
  const generators = new Map<string, Generator>()
  const entries: Entry[] = []
  for (const [suite, text] of texts) {
    const file = parseSchemaFile(text)
    files.set(suite, file)
    const { env, entries: suiteEntries } = resolveSchema(file)
    generators.set(suite, new Generator(env))
    for (const e of suiteEntries) entries.push({ suite, ...e })
  }
  const pools = {
    secrets: entries.filter((e) => e.hasSecret),
    ruled: entries.filter((e) => e.hasRule || e.hasTime),
    streams: entries.filter((e) => e.stream),
    deprecated: entries.filter((e) => e.hasDeprecated),
  }

  // ── runners ────────────────────────────────────────────────
  const wanted = args.runners!.split(",").filter((x) => x !== "")
  const runners = wanted.map((name) => makeRunner(name, files))

  const runBatch = (tag: string, cases: readonly AllErrorsCase[]): Outcome[][] => {
    const file = join(out, `${tag}.txt`)
    const byRunner = runners.map((r) => r.run(file, cases).map(judged))
    return cases.map((_, i) => byRunner.map((rs) => rs[i]!))
  }

  /** Pattern of disagreement across runners in `all` mode plus `first`-mode consistency per runner. */
  const evaluate = (allOutcomes: readonly Outcome[], firstOutcomes: readonly Outcome[]): { pattern: string; bad: boolean; notes: string[] } => {
    const ref = allOutcomes[0]!
    const parts: string[] = []
    const notes: string[] = []
    let bad = ref.kind === "crash"
    parts.push(ref.kind === "crash" ? "crash" : "ok")
    for (let i = 1; i < allOutcomes.length; i++) {
      const o = allOutcomes[i]!
      if (o.kind === "crash") {
        parts.push("crash")
        bad = true
      } else if (allAgrees(ref, o)) {
        parts.push("=")
      } else {
        parts.push("diff")
        bad = true
      }
    }
    for (let i = 0; i < runners.length; i++) {
      const err = firstConsistent(allOutcomes[i]!, firstOutcomes[i]!)
      if (err !== undefined) {
        parts.push(`${runners[i]!.name}:first`)
        notes.push(`${runners[i]!.name} first/all mismatch: ${err}`)
        bad = true
      }
    }
    return { pattern: parts.join(" "), bad, notes }
  }

  const evalCases = (cs: readonly AllErrorsCase[]): string[] => {
    const firstCs = cs.map((c): AllErrorsCase => ({ ...c, mode: "first" }))
    const allRs = runBatch("shrink-all", cs)
    const firstRs = runBatch("shrink-first", firstCs)
    return cs.map((_, i) => evaluate(allRs[i]!, firstRs[i]!).pattern)
  }

  // ── run ────────────────────────────────────────────────────
  const rng = new Rng(seed)
  console.log(
    `seed ${seed}: ${count} all-errors cases (${entries.length} types in ${files.size} schemas: ` +
      `${pools.streams.length} streams, ${pools.secrets.length} secret, ${pools.ruled.length} ruled/time, ${pools.deprecated.length} deprecated) ` +
      `through ${runners.map((r) => r.name).join(", ")}`,
  )

  const found = new Map<
    string,
    { case: AllErrorsCase; pattern: string; all: Outcome[]; first: Outcome[]; notes: string[]; hits: number }
  >()
  let validCases = 0
  let multiErrorCases = 0
  let hintCases = 0
  let syntaxCases = 0
  let secretErrorCases = 0
  let ruleErrorCases = 0
  let streamCases = 0

  for (let done = 0; done < count; done += batchSize) {
    const n = Math.min(batchSize, count - done)
    const cases = Array.from({ length: n }, () => generateCase(rng, entries, pools, generators))
    const firstCases = cases.map((c): AllErrorsCase => ({ ...c, mode: "first" }))
    const allResults = runBatch("cases-all", cases)
    const firstResults = runBatch("cases-first", firstCases)

    for (let i = 0; i < n; i++) {
      const c = cases[i]!
      const allRs = allResults[i]!
      const firstRs = firstResults[i]!
      const ref = allRs[0]!
      if (ref.kind === "ok") {
        const errs = ref.issues.filter(isError)
        const hints = ref.issues.filter((x) => x.kind === "hint")
        if (errs.length === 0) validCases++
        if (errs.length >= 2) multiErrorCases++
        if (hints.length > 0) hintCases++
        if (ref.issues.some((x) => x.kind === "syntax")) syntaxCases++
        if (ref.issues.some((x) => x.code === "invalid-secret")) secretErrorCases++
        if (ref.issues.some((x) => x.code === "rule-rejected" || x.code === "invalid-time")) ruleErrorCases++
      }
      if (pools.streams.some((s) => s.suite === c.suite && s.type === c.type)) streamCases++

      const ev = evaluate(allRs, firstRs)
      if (!ev.bad) continue
      const groupKey = `${c.suite}.${c.type} ${ev.pattern}`
      const seen = found.get(groupKey)
      if (seen) {
        seen.hits++
        continue
      }
      console.error(`disagreement on ${c.suite}.${c.type} (${ev.pattern}); shrinking`)
      const small = shrinkCase(c, ev.pattern, evalCases)
      const smallAll = runBatch("shrink-all", [small])[0]!
      const smallFirst = runBatch("shrink-first", [{ ...small, mode: "first" }])[0]!
      const smallEv = evaluate(smallAll, smallFirst)
      found.set(groupKey, {
        case: small,
        pattern: smallEv.pattern,
        all: smallAll,
        first: smallFirst,
        notes: smallEv.notes,
        hits: 1,
      })
    }
    process.stdout.write(`  ${Math.min(done + n, count)} cases, ${found.size} disagreements\n`)
  }

  console.log(
    `${validCases} valid, ${count - validCases} failing (${multiErrorCases} multi-error, ${hintCases} with hints, ` +
      `${syntaxCases} syntax, ${secretErrorCases} invalid-secret, ${ruleErrorCases} rule/time, ${streamCases} stream)`,
  )
  const failDir = join(out, "failures")
  mkdirSync(failDir, { recursive: true })
  if (found.size === 0) {
    console.log("no disagreements")
    return 0
  }

  let idx = 0
  for (const [key, f] of found) {
    const textShown = decodeUtf8(f.case.bytes)
    const lines = [
      `DISAGREEMENT ${idx} ${key} (${f.hits} cases; shrunk)`,
      `  case: ${f.case.suite} ${f.case.type} ${textShown !== undefined ? JSON.stringify(textShown) : `hex:${Buffer.from(f.case.bytes).toString("hex")}`}`,
      `  line: ${caseLine(f.case)}`,
      ...f.notes.map((n) => `  note: ${n}`),
      "  -- all mode --",
      ...f.all.map((o, i) => `  ${runners[i]!.name.padEnd(11)} ${formatOutcome(o)}`),
      "  -- first mode --",
      ...f.first.map((o, i) => `  ${runners[i]!.name.padEnd(11)} ${formatOutcome(o)}`),
    ]
    const report = lines.join("\n")
    writeFileSync(join(failDir, `${idx}.haus`), f.case.bytes)
    writeFileSync(join(failDir, `${idx}.txt`), report + "\n")
    console.log(`\n${report}`)
    idx++
  }
  return 1
}

if (import.meta.url === `file://${process.argv[1]}`) process.exitCode = await run(process.argv.slice(2))
