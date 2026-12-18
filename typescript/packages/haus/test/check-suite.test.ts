/**
 * The checker suite (test-suite/check, spec §14, §15, §16): the warnings of
 * schema files, and the hints and errors of checking data. Both are compared
 * as multisets of (code, place): the line and column of a warning or a
 * syntax error, the path of the others. Data is checked as text, with
 * `checkText`, so a stream is read item by item as the checker reads it.
 */
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { describe, expect, it } from "vitest"
import { canonical, checkText, parseAll, parseSchemaFile, type CheckIssue, type Value } from "../src/index.js"

const CASES = join(import.meta.dirname, "../../../../test-suite/check/cases.haus")

const field = (v: Value, key: string): Value | undefined => (v.kind === "record" ? v.fields.get(key) : undefined)
const str = (v: Value | undefined): string => {
  if (v?.kind !== "string") throw new Error(`not a string: ${v && canonical(v)}`)
  return v.value
}
const items = (v: Value | undefined): readonly Value[] => {
  if (v?.kind !== "array") throw new Error(`not an array: ${v && canonical(v)}`)
  return v.items
}
/** `Tag(a, b, …)` as `Tag a b …`, numbers and strings as their text. */
const show = (v: Value): string => {
  if (v.kind !== "variant") throw new Error(`not an entry: ${canonical(v)}`)
  return [v.tag, ...v.args.map((a) => (a.kind === "string" ? a.value : a.kind === "number" ? a.text : canonical(a)))].join(" ")
}
/** An issue as the suite writes it. */
const entry = (i: CheckIssue): string =>
  i.path === undefined ? `Syntax ${i.code} ${i.line} ${i.column}` : `${i.severity === "hint" ? "Hint" : "Error"} ${i.code} ${i.path}`
/** A multiset, as a sorted list; `invalid-utf8` by its code only, as its place is informative (spec §8). */
const multiset = (xs: readonly string[]): string[] => xs.map((x) => (x.startsWith("Syntax invalid-utf8 ") ? "Syntax invalid-utf8" : x)).sort()

/** The length of the UTF-8 sequence a lead byte starts; 0 if it starts none. */
const width = (b: number): number => (b < 0x80 ? 1 : b >= 0xc2 && b <= 0xdf ? 2 : b >= 0xe0 && b <= 0xef ? 3 : b >= 0xf0 && b <= 0xf4 ? 4 : 0)
const strict = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })
const decoded = (bytes: Uint8Array): string | undefined => {
  try {
    return strict.decode(bytes)
  } catch {
    return undefined
  }
}
/**
 * A `data` byte string as a JavaScript string (test-suite/README.md): each
 * byte that isn't part of a well-formed UTF-8 sequence as an unpaired
 * surrogate, U+DC00 plus the byte, which the checker rejects as `invalid-utf8`.
 */
const hostText = (bytes: Uint8Array): string => {
  let out = ""
  for (let i = 0; i < bytes.length; ) {
    const n = width(bytes[i]!)
    const char = n > 0 && i + n <= bytes.length ? decoded(bytes.subarray(i, i + n)) : undefined
    out += char ?? String.fromCharCode(0xdc00 + bytes[i]!)
    i += char === undefined ? 1 : n
  }
  return out
}
/** The data of a case: a string, or a byte string for a text that isn't UTF-8. */
const dataText = (v: Value | undefined): string => (v?.kind === "bytes" ? hostText(v.bytes) : str(v))

const all = parseAll(readFileSync(CASES, "utf8")).map((v) => {
  if (v.kind !== "variant" || (v.tag !== "Schema" && v.tag !== "Data") || v.args[0] === undefined) throw new Error(`not a case: ${canonical(v)}`)
  return { kind: v.tag, fields: v.args[0] }
})

describe("checker suite", () => {
  it("has cases", () => expect(all.length).toBeGreaterThan(0))

  const schemaCases = all.filter((c) => c.kind === "Schema").map(({ fields }) => ({ schema: str(field(fields, "schema")), want: items(field(fields, "warnings")).map(show) }))
  it.each(schemaCases)("schema $schema", ({ schema, want }) => {
    const warnings = parseSchemaFile(schema).warnings.map((w) => `Warning ${w.code} ${w.line} ${w.column}`)
    expect(multiset(warnings)).toEqual(multiset(want))
  })

  const dataCases = all.filter((c) => c.kind === "Data").map(({ fields }) => {
    const first = field(fields, "first")
    return {
      schema: str(field(fields, "schema")), type: str(field(fields, "type")), data: dataText(field(fields, "data")),
      first: first?.kind === "variant" && first.tag === "True",
      want: items(field(fields, "issues")).map(show),
    }
  })
  it.each(dataCases)("data $data (first: $first)", ({ schema, type, data, first, want }) => {
    const report = checkText(parseSchemaFile(schema), type, data, { first })
    expect(multiset(report.issues.map(entry))).toEqual(multiset(want))
    expect(report.stopped).toBe(false)
  })
})
