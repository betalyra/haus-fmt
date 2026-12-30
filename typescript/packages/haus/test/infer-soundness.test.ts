import { readdirSync, readFileSync } from "node:fs"
import { join, resolve as resolvePath } from "node:path"
import { describe, expect, it } from "vitest"
import {
  compileSchemaFile,
  hoverAt,
  hoverContext,
  hoverMarkdown,
  inferSchema,
  parseAll,
  parseOptionsOf,
  parseSchemaFile,
  Sources,
  type Value,
} from "../src/index.js"
import { plainDeclarations } from "../src/plain.js"
import * as h from "../src/schema.js"

/** Compile an inferred schema and verify every value in `values` decodes under it. */
function checkRoundTrip(values: readonly Value[], allowAny = true): string {
  const result = inferSchema(values, { allowAny })
  if (result._tag !== "Success") {
    throw new Error(`inferSchema failed:\n${result.failure.message}`)
  }
  const text = result.success
  const sources = Sources.make("inferred.schema.haus", { "inferred.schema.haus": text })
  if (sources._tag === "Failure") throw sources.failure
  const { schemas, streams } = compileSchemaFile(text, parseOptionsOf(sources.success).options)
  const rootName = values.length !== 1 ? "Item" : "Root"
  const schema = schemas[rootName]
  if (!schema) throw new Error(`missing ${rootName} in compiled schema:\n${text}`)
  if (values.length !== 1) expect(streams.has("Root")).toBe(true)
  for (const v of values) h.decode(schema, v)
  return text
}

describe("inference soundness & validity (Appendix A)", () => {
  it("N1: never leaks secret tags or values into hover inference", () => {
    const file = parseSchemaFile("type Root = < A { password: Secret < Other > } >")
    const text = "A { password: Hunter2, extra: A { password: Foo } }"
    const ctx = hoverContext(text, { file, type: "Root" })

    const outer = hoverAt(ctx, 0)!
    expect(outer.schema).toBeDefined()
    expect(outer.inferred).toBeUndefined()
    expect(hoverMarkdown(outer)).not.toContain("Hunter2")

    const secret = hoverAt(ctx, text.indexOf("Hunter2"))!
    expect(secret.secret).toBe(true)
    expect(secret.inferred).toBeUndefined()
    expect(hoverMarkdown(secret)).not.toContain("Hunter2")

    const extra = hoverAt(ctx, text.indexOf("A", 1))!
    expect(extra.inferred?.type).toBeDefined()
    expect(extra.inferred?.type).not.toContain("Hunter2")
    expect(hoverMarkdown(extra)).not.toContain("Hunter2")
  })

  it("C1 & H1: emits std/time and std/uuid imports only when every value passes the rule", () => {
    const valid = parseAll(`{
      d: Date("2026-01-01"),
      t: Time("12:30:00"),
      dt: DateTime("2026-01-01T12:30:00"),
      i: Instant("2026-01-01T12:30:00Z"),
      z: ZonedDateTime("2026-01-01T12:30:00Z[UTC]"),
      dur: Duration("PT1H"),
      ym: YearMonth("2026-01"),
      tz: TimeZone("Europe/Lisbon"),
      u: Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"),
    }`)
    const schema = checkRoundTrip(valid, false)
    expect(schema).toContain("import std/time (Date, Time, DateTime, Instant, ZonedDateTime, Duration, YearMonth, TimeZone)")
    expect(schema).toContain("import std/uuid (Uuid)")

    // Invalid std/time and Uuid strings fall back to plain variant tags and still compile & decode.
    const invalid = parseAll('{ d: Date("not-a-date"), dur: Duration("forever"), u: Uuid("NOT-A-UUID") }')
    const fallback = checkRoundTrip(invalid, false)
    expect(fallback).not.toContain("import std/time")
    expect(fallback).not.toContain("import std/uuid")
    expect(fallback).toContain("d: < Date String >")
    expect(fallback).toContain("dur: < Duration String >")
    expect(fallback).toContain("u: < Uuid String >")

    // Mixing a valid date with an invalid one at the same position falls back to < Date String >.
    const mixed = checkRoundTrip(parseAll('[Date("2026-01-01"), Date("soon")]'), false)
    expect(mixed).not.toContain("import std/time")
    expect(mixed).toContain("Array < Date String >")
  })

  it("imports the official packages' types where every value is one, its rule included", () => {
    const all = checkRoundTrip(parseAll(`{
      price: Money(19.90, EUR), at: LatLng(38.7, -9), box: BBox(LatLng(0, 1), LatLng(2, 3)),
      url: Url("https://example.org/"), mail: Email("ada@example.org"), ip: Ip("::1"),
      tips: [Money(1, EUR), Money(2.50, BTC)], maybe: Some(Money(1, EUR)),
    }`), false)
    expect(all).toContain("import @haus-fmt/money (Money)\nimport @haus-fmt/geo (LatLng, BBox)\nimport @haus-fmt/net (Url, Email, Ip)\n")
    expect(all).toContain("price: Money,")
    expect(all).toContain("box: BBox,")
    expect(all).toContain("tips: Array Money,")
    expect(all).toContain("maybe: Maybe Money,")

    // A value the rule or the shape rejects: the tag is one of the data's own.
    for (const [text, type] of [
      ["Money(19.90, Eur)", "< Money Decimal < Eur > >"],
      ['Money("19.90", EUR)', "< Money String < EUR > >"],
      ["[Money(1, EUR), Money(1, Eur)]", "Array < Money Int < EUR | Eur > >"],
      ["LatLng(91, 0)", "< LatLng Int Int >"],
      ['Url("example.org")', "< Url String >"],
      ["Money { amount: 1 }", "< Money { amount: Int } >"],
    ] as const) {
      const schema = checkRoundTrip(parseAll(text), false)
      expect(schema).not.toContain("import")
      expect(schema).toContain(type)
    }
    // Beside other tags it is a case, as `Date` is.
    expect(checkRoundTrip(parseAll("[Money(1, EUR), Free]"), false)).toContain("Money Int < EUR >")
  })

  it("C2 & M4: recursive types never redefine prelude names or shadow plain.ts built-ins", () => {
    for (const tag of ["Map", "Result", "Bytes", "Any", "Secret", "Int8", "Float64", "Date", "Uuid", "Money", "Ip"]) {
      const schema = checkRoundTrip(parseAll(`${tag} { next: ${tag} {} }`), false)
      expect(schema).toContain(`type ${tag}Type =`)
    }
    for (const tag of ["ReadonlyArray", "Uint8Array"]) {
      const dts = plainDeclarations(`${tag} { next: ${tag} {} }`)
      expect(dts).not.toMatch(new RegExp(`^type ${tag} =`, "m"))
      expect(dts).toContain(`type ${tag}Type =`)
    }
  })

  it("C3 & N3: escapes control and bidi characters in inferred schemas and plain.ts .d.ts", () => {
    const text = '{ "a\\u{1}b": 1, "a\\u{7F}b": 2, "a\\u{202E}b": 3, "a\\u{2028}b": 4 }'
    const schema = checkRoundTrip(parseAll(text), false)
    expect(schema).toContain('"a\\u{1}b": Int')
    expect(schema).toContain('"a\\u{7F}b": Int')
    expect(schema).toContain('"a\\u{202E}b": Int')
    expect(schema).not.toMatch(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\u2028\u2029\u202a-\u202e\u2066-\u2069]/)

    const dts = plainDeclarations(text)
    expect(dts).not.toMatch(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f\u2028\u2029\u202a-\u202e\u2066-\u2069]/)
    expect(dts).toContain("\\u202e")
  })

  it("H2: plainDeclarations emits one tuple branch per arity for multi-arity tags", () => {
    const dts = plainDeclarations('[P(1), P(1, "a")]')
    expect(dts).toContain('{ readonly _tag: "P"; readonly values: readonly [bigint] }')
    expect(dts).toContain('{ readonly _tag: "P"; readonly values: readonly [bigint, string] }')
  })

  it("H3: empty document under allowAny emits a Stream that compiles", () => {
    const schema = checkRoundTrip([], true)
    expect(schema).toContain("type Root = Stream Item")
  })

  it("M3: hoverAt resolves merged shapes before reading occurrences", () => {
    const text = "Comment { replies: [Note, Comment { replies: [] }] }"
    const ctx = hoverContext(text)
    const noteHit = hoverAt(ctx, text.indexOf("Note"))!
    const innerHit = hoverAt(ctx, text.indexOf("Comment", 1))!
    expect(noteHit.inferred?.occurrences).toBe(3)
    expect(innerHit.inferred?.occurrences).toBe(3)
  })

  it("N2: deep nesting (>128 levels) reports too-deep strictly and compiles with allowAny", () => {
    const deepArrays = "[".repeat(160) + "1" + "]".repeat(160)
    const vals = parseAll(deepArrays)
    const strict = inferSchema(vals)
    expect(strict._tag).toBe("Failure")
    if (strict._tag === "Failure") {
      expect(strict.failure.problems.some((p) => p.kind === "too-deep")).toBe(true)
    }
    checkRoundTrip(vals, true)

    // Deep non-recursive records (distinct field names at every level).
    let deepRec = "1"
    for (let i = 150; i >= 0; i--) deepRec = `{ k${i}: ${deepRec} }`
    const recVals = parseAll(deepRec)
    expect(inferSchema(recVals)._tag).toBe("Failure")
    checkRoundTrip(recVals, true)
  })

  it("N2: schema exceeding 1 MiB reports too-large strictly and compiles with allowAny", () => {
    const fields = Array.from({ length: 70_000 }, (_, i) => `f${i}: 1`).join(", ")
    const vals = parseAll(`{ ${fields} }`)
    const strict = inferSchema(vals)
    expect(strict._tag).toBe("Failure")
    if (strict._tag === "Failure") {
      expect(strict.failure.problems[0]?.kind).toBe("too-large")
    }
    checkRoundTrip(vals, true)
  })

  it("R1, R2, R3: Ok/Err non-recursive, record compatibility guard, and escaped key signatures", () => {
    // R1: nested Ok/Err do not falsely merge into mixed-kinds.
    checkRoundTrip(parseAll("Ok(Ok(1))"), false)
    checkRoundTrip(parseAll('Err(Err("boom"))'), false)

    // R2: unrelated nested records sharing key names do not falsely merge into mixed-kinds.
    const unrelated = checkRoundTrip(parseAll('{ id: 1, value: { id: 2, value: "hi" } }'), false)
    expect(unrelated).not.toContain("Any")

    // R2: genuinely recursive records with compatible fields still fold into a recursive Node.
    const linked = checkRoundTrip(parseAll("{ id: 1, next: Some { id: 2, next: None } }"), false)
    expect(linked).toContain("type Node =")
    const tree = checkRoundTrip(parseAll('{ name: "a", kids: [{ name: "b", kids: [] }] }'), false)
    expect(tree).toContain("type Node =")

    // R3: comma in key does not collide with separate keys.
    const comma = checkRoundTrip(parseAll('{ "a,b": { a: 1, b: 2 } }'), false)
    expect(comma).not.toContain("type Node =")
  })
})

describe("inference corpus law: every valid .haus file in the repo compiles and round-trips", () => {
  const repoRoot = resolvePath(import.meta.dirname, "../../../..")
  const roots = ["test-suite", "examples", "website/src"].map((p) => join(repoRoot, p))

  const collectHaus = (dir: string, out: string[] = []): string[] => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = join(dir, entry.name)
      if (entry.isDirectory()) collectHaus(full, out)
      else if (entry.name.endsWith(".haus") && !entry.name.endsWith(".schema.haus")) out.push(full)
    }
    return out
  }

  it("all parseable .haus files infer a valid schema that decodes every value", () => {
    const files = roots.flatMap((r) => collectHaus(r))
    expect(files.length).toBeGreaterThan(50)
    let checked = 0
    for (const file of files) {
      let values: Value[]
      try {
        values = parseAll(readFileSync(file, "utf8"))
      } catch {
        continue
      }
      checked++
      checkRoundTrip(values, true)
    }
    expect(checked).toBeGreaterThan(100)
  })
})

describe("inference randomized soundness property", () => {
  // Deterministic LCG PRNG for reproducible tests.
  let seed = 0x5eed1234
  const next = () => ((seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 0x100000000)
  const pick = <T>(xs: readonly T[]): T => xs[Math.floor(next() * xs.length)]!

  const keys = ["id", "value", "a", "b", "a,b", "k\\u{1}", "k\\u{202E}", "k\\u{7F}", "next", "items"]
  const tags = ["A", "B", "Ok", "Err", "Some", "None", "True", "False", "Map", "Result", "Date", "Uuid", "ReadonlyArray"]
  const scalars = [
    "0",
    "42",
    "1.50",
    "-9007199254740993",
    '"hello"',
    '"2026-01-01"',
    '"not-a-date"',
    '"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"',
    'x"deadbeef"',
  ]

  const gen = (depth: number): string => {
    if (depth <= 0 || next() < 0.35) return pick(scalars)
    const kind = Math.floor(next() * 4)
    if (kind === 0) {
      const n = Math.floor(next() * 3)
      return `[${Array.from({ length: n }, () => gen(depth - 1)).join(", ")}]`
    }
    if (kind === 1) {
      const n = Math.floor(next() * 3)
      const chosen = new Set<string>()
      while (chosen.size < n) chosen.add(pick(keys))
      return `{ ${[...chosen].map((k) => `${/^[a-z_][A-Za-z0-9_]*$/.test(k) ? k : `"${k}"`}: ${gen(depth - 1)}`).join(", ")} }`
    }
    const tag = pick(tags)
    const form = Math.floor(next() * 3)
    if (form === 0) return tag
    if (form === 1) return `${tag} { ${pick(["id", "next", "a"])}: ${gen(depth - 1)} }`
    const arity = 1 + Math.floor(next() * 2)
    return `${tag}(${Array.from({ length: arity }, () => gen(depth - 1)).join(", ")})`
  }

  it("holds across 150 randomized documents", () => {
    for (let i = 0; i < 150; i++) {
      const count = Math.floor(next() * 4)
      const doc = Array.from({ length: count }, () => gen(4)).join(", ")
      const values = parseAll(doc)
      checkRoundTrip(values, true)
    }
  })
})
