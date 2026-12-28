/**
 * The cases of the all-errors fuzzer (all-errors.ts, and ../next): documents and streams for the types of the schema
 * files, right, with one mistake, or with several; and how an issue is written down to compare it.
 */
import { parseAll, type CheckIssue, type SchemaFile } from "../../typescript/packages/haus/dist/index.js"
import type { Rng } from "./generate.ts"
import { Generator, onlyNamed, type Env, type RecordPayload, type Type } from "./schema-gen.ts"

export interface Issue {
  readonly kind: "error" | "hint" | "syntax"
  readonly code: string
  readonly place: string
  readonly line: number
  readonly column: number
}

export interface AllErrorsCase {
  readonly suite: string
  readonly type: string
  readonly mode: "all" | "first"
  readonly bytes: Uint8Array
}

// ── UTF-8 to JS string for TypeScript's checkText ────────────

const utf8Width = (b: number): number =>
  b < 0x80 ? 1 : b >= 0xc2 && b <= 0xdf ? 2 : b >= 0xe0 && b <= 0xef ? 3 : b >= 0xf0 && b <= 0xf4 ? 4 : 0
const strictUtf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })
export const decodeUtf8 = (b: Uint8Array): string | undefined => {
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

export const toIssue = (i: CheckIssue): Issue =>
  i.path === undefined
    ? { kind: "syntax", code: i.code, place: "", line: i.line ?? 0, column: i.column ?? 0 }
    : { kind: i.severity === "hint" ? "hint" : "error", code: i.code, place: i.path, line: 0, column: 0 }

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

export const isError = (i: Issue): boolean => i.kind === "error" || i.kind === "syntax"

/** Sorted multiset of issue keys. */
export const multiset = (issues: readonly Issue[]): string[] => issues.map(issueKey).sort()

/** Spec §14 minimum cap for errors and hints (OCaml caps at 100; TS/Rust/Go/Zig/Blood at 200). */
const MIN_CAP = 100

export type Outcome =
  | { readonly kind: "ok"; readonly issues: readonly Issue[] }
  | { readonly kind: "crash"; readonly reason: string }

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

export interface Entry {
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
export const toBytes = (s: string): Uint8Array => enc.encode(s)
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

/** The types that a case can name, and a generator of cases for them. */
export const allErrorsCases = (files: ReadonlyMap<string, SchemaFile>) => {
  const generators = new Map<string, Generator>()
  const entries: Entry[] = []
  for (const [suite, file] of files) {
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
  return { entries, pools, generate: (rng: Rng): AllErrorsCase => generateCase(rng, entries, pools, generators) }
}
