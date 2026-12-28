/** The stream suite (test-suite/stream, spec §6, §7): every case whole, one character (or byte) at a time, and split at every position; and the limits suite (test-suite/limits). */
import { readFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { describe, expect, it } from "vitest"
import { arr, canonical, compileSchemaFile, equals, errorCode, formatPath, fromHausJson, fromHausJsonLines, HausDecodeError, HausSyntaxError, importJson, MAX_SUPPORTED_DEPTH, parse, parseAll, parseStream, type Limits, type Value } from "../src/index.js"
import * as h from "../src/schema.js"
import { hostText } from "./host-text.js"

/** HAUS_STREAM_SUITE: another directory with the suite's limits.cases.haus. */
const CASES = join(process.env.HAUS_STREAM_SUITE ?? join(import.meta.dirname, "../../../../test-suite/stream"), "limits.cases.haus")

type Text = string | Uint8Array

interface Case {
  readonly text: Text
  readonly maxValueLength: number
  readonly strict: boolean
  readonly result: Outcome
}

const field = (v: Value, key: string): Value | undefined => (v.kind === "record" ? v.fields.get(key) : undefined)

/** A text that isn't UTF-8 is a byte string. */
const textOf = (v: Value): Text => {
  const text = field(v, "text")
  if (text?.kind !== "string" && text?.kind !== "bytes") throw new Error(`not a case: ${canonical(v)}`)
  return text.kind === "string" ? text.value : text.bytes
}

const toCase = (v: Value): Case => {
  const max = field(v, "maxValueLength")
  const strict = field(v, "strict")
  const result = field(v, "result")
  const line = field(v, "line")
  const column = field(v, "column")
  // `line` and `column`, both or neither: where the error is, for every split.
  if ((line === undefined) !== (column === undefined)) throw new Error(`line without column: ${canonical(v)}`)
  const at = line?.kind === "number" && column?.kind === "number" ? `${line.text}:${column.text}` : undefined
  if (max?.kind !== "number" || result?.kind !== "variant") throw new Error(`not a case: ${canonical(v)}`)
  const arg = result.args[0]
  const before = field(v, "before")
  return {
    text: textOf(v),
    maxValueLength: Number(max.text),
    strict: strict?.kind === "variant" && strict.tag === "True",
    result:
      result.tag === "Ok" && arg?.kind === "array"
        ? { ok: true, values: arg.items }
        : result.tag === "Err" && arg?.kind === "string"
          ? { ok: false, code: arg.value, ...(at === undefined ? {} : { at }), ...(before?.kind === "array" ? { before: before.items } : {}) }
          : (() => { throw new Error(`not a result: ${canonical(result)}`) })(),
  }
}

type Outcome = { readonly ok: true; readonly values: readonly Value[] } | { readonly ok: false; readonly code: string; readonly at?: string; readonly before?: readonly Value[] }

const read = async (c: Case, chunks: readonly Text[]): Promise<Outcome> => {
  const values: Value[] = []
  try {
    for await (const v of parseStream(chunks, { limits: { maxTextLength: c.maxValueLength }, requireTerminator: c.strict })) values.push(v)
    return { ok: true, values }
  } catch (e) {
    return { ok: false, code: errorCode(e) ?? String(e), ...(e instanceof HausSyntaxError ? { at: `${e.line}:${e.column}` } : {}), before: values }
  }
}

/** Whole, one character at a time, and in two pieces split at every position (in code points). */
const splits = (text: Text): [string, readonly Text[]][] => {
  if (typeof text !== "string") {
    const bytes = Array.from(text, (_, i) => text.slice(i, i + 1))
    return [["whole", [text]], ["by byte", bytes], ...bytes.map((_, k): [string, readonly Text[]] => [`split at byte ${k}`, [text.slice(0, k), text.slice(k)]])]
  }
  const chars = [...text]
  return [
    ["whole", [text]],
    ["by character", chars],
    ...chars.map((_, k): [string, readonly Text[]] => [`split at ${k}`, [chars.slice(0, k).join(""), chars.slice(k).join("")]]),
  ]
}

const sameValues = (got: readonly Value[], want: readonly Value[]): boolean => got.length === want.length && got.every((v, i) => equals(v, want[i]!))
/** The place of an invalid byte is informative (spec §8): the reader gives the decoder's error, without one. */
const same = (got: Outcome, want: Outcome): boolean =>
  got.ok && want.ok
    ? sameValues(got.values, want.values)
    : !got.ok && !want.ok && got.code === want.code && (want.at === undefined || want.code === "invalid-utf8" || got.at === want.at) && (want.before === undefined || sameValues(got.before!, want.before))

const show = (o: Outcome): string => (o.ok ? `Ok [${o.values.map((v) => canonical(v)).join(", ")}]` : `Err ${o.code} at ${o.at ?? "?"} after ${(o.before ?? []).map((v) => canonical(v)).join(", ")}`)

const cases = parseAll(readFileSync(CASES, "utf8")).map(toCase)

describe("stream suite", () => {
  it("has its cases", () => expect(cases.length).toBeGreaterThanOrEqual(32))
  it("has cases with a place", () => expect(cases.filter((c) => !c.result.ok && c.result.at !== undefined).length).toBeGreaterThan(0))
  for (const c of cases) {
    it(`${typeof c.text === "string" ? JSON.stringify(c.text) : Buffer.from(c.text).toString("latin1")} max ${c.maxValueLength}${c.strict ? " strict" : ""}`, async () => {
      const failures: string[] = []
      for (const [how, chunks] of splits(c.text)) {
        const got = await read(c, chunks)
        if (!same(got, c.result)) failures.push(`${how}: ${show(got)}`)
      }
      expect(failures).toEqual([])
    })
  }
})

/** `whole`: parsing the same text whole, with the default limits. */
describe("stream suite, parsed whole", () => {
  const wholes = parseAll(readFileSync(CASES, "utf8")).flatMap((v) => {
    const whole = field(v, "whole")
    if (whole === undefined) return []
    const text = textOf(v)
    const arg = whole.kind === "variant" ? whole.args[0] : undefined
    if (arg?.kind !== "array" && arg?.kind !== "string") throw new Error(`not a case: ${canonical(v)}`)
    return [{ text: typeof text === "string" ? text : hostText(text), want: arg.kind === "string" ? `Err ${arg.value}` : canonical(arg) }]
  })
  it("has cases", () => expect(wholes.length).toBeGreaterThan(0))
  it.each(wholes)("$text", ({ text, want }) => {
    let got: string
    try {
      got = canonical(arr(parseAll(text)))
    } catch (e) {
      got = `Err ${errorCode(e) ?? String(e)}`
    }
    expect(got).toBe(want)
  })
})

/** document.cases.haus: single documents (spec §6). */
describe("single documents", () => {
  const docs = parseAll(readFileSync(join(dirname(CASES), "document.cases.haus"), "utf8")).map((v) => {
    const text = textOf(v)
    const result = field(v, "result")
    if (result?.kind !== "variant" || result.args[0] === undefined) throw new Error(`not a case: ${canonical(v)}`)
    return { text: typeof text === "string" ? text : hostText(text), want: result.tag === "Ok" ? `Ok ${canonical(result.args[0])}` : `Err ${result.args[0].kind === "string" ? result.args[0].value : "?"}` }
  })
  it("has cases", () => expect(docs.length).toBeGreaterThan(0))
  it.each(docs)("$text", ({ text, want }) => {
    let got: string
    try {
      got = `Ok ${canonical(parse(text))}`
    } catch (e) {
      got = `Err ${errorCode(e) ?? String(e)}`
    }
    expect(got).toBe(want)
  })
})

/** typed.schema.haus and typed.cases.haus: streams decoded with a type (spec §15). */
describe("typed streams", () => {
  const dir = dirname(CASES)
  const { schemas, streams } = compileSchemaFile(readFileSync(join(dir, "typed.schema.haus"), "utf8"))
  const typed = parseAll(readFileSync(join(dir, "typed.cases.haus"), "utf8")).map((v) => {
    if (v.kind !== "variant" || v.args[0] === undefined) throw new Error(`not a case: ${canonical(v)}`)
    const f = (k: string) => field(v.args[0]!, k)
    const type = f("type")
    if (type?.kind !== "string") throw new Error(`not a case: ${canonical(v)}`)
    const want = v.tag === "Ok" ? `Ok ${canonical(f("output")!)}` : `Err ${(f("code") as { value: string }).value} ${(f("path") as { value: string }).value}`
    return { type: type.value, text: textOf(v.args[0]!), want }
  })
  it("has cases", () => expect(typed.length).toBeGreaterThan(0))
  it.each(typed)("$type $text", async ({ type, text, want }) => {
    const schema = schemas[type]!
    let got: string
    try {
      if (streams.has(type)) {
        const out: Value[] = []
        for await (const item of h.decodeStream(schema, [text])) out.push(h.encode(schema, item))
        got = `Ok ${canonical(arr(out))}`
      } else got = `Ok ${canonical(h.encode(schema, h.parse(schema, typeof text === "string" ? text : hostText(text))))}`
    } catch (e) {
      got = `Err ${errorCode(e) ?? String(e)} ${e instanceof HausDecodeError ? formatPath(e.path) : "-"}`
    }
    expect(got).toBe(want)
  })
})

/** limits/cases.haus (spec §7): each case with limits of its own; the head of the file says how one is written. */
describe("limits suite", () => {
  const LIMITS = ["maxDepth", "maxNumberLength", "maxExponent", "maxTextLength"] as const
  const FIELDS: ReadonlySet<string> = new Set([...LIMITS, "do", "text", "result", "line", "column"])
  const anything = compileSchemaFile("type A = Any").schemas.A as h.Schema<Value>

  const all = async (values: AsyncIterable<Value>): Promise<readonly Value[]> => {
    const out: Value[] = []
    for await (const v of values) out.push(v)
    return out
  }

  /** What each `do` calls, with the pieces of a text that is read in pieces. */
  const READ: Record<string, (text: string, limits: Partial<Limits>, pieces: readonly Text[]) => readonly Value[] | Promise<readonly Value[]>> = {
    Parse: (text, limits) => [parse(text, limits)],
    Stream: (_, limits, pieces) => all(parseStream(pieces, { limits })),
    ReadJson: (text, limits) => [fromHausJson(text, limits)],
    ImportJson: (text, limits) => [importJson(text, limits)],
    ReadJsonLines: (_, limits, pieces) => all(fromHausJsonLines(pieces, { limits })),
    Write: (text, limits) => [h.encode(anything, parse(text), limits)],
  }

  const limitOf = (v: Value): number => {
    if (v.kind === "variant" && v.tag === "Unsupported") return MAX_SUPPORTED_DEPTH + 1
    if (v.kind !== "number") throw new Error(`not a limit: ${canonical(v)}`)
    return Number(v.text)
  }

  const load = (v: Value) => {
    const action = field(v, "do")
    const text = field(v, "text")
    const result = field(v, "result")
    const [line, column] = [field(v, "line"), field(v, "column")]
    const read = action?.kind === "variant" && Object.hasOwn(READ, action.tag) ? READ[action.tag] : undefined
    const arg = result?.kind === "variant" ? result.args[0] : undefined
    const unknown = v.kind === "record" ? [...v.fields.keys()].filter((k) => !FIELDS.has(k)) : []
    if (read === undefined || text?.kind !== "string" || unknown.length > 0 || (line === undefined) !== (column === undefined)) throw new Error(`not a case: ${canonical(v)}`)
    const want: Outcome =
      result?.kind === "variant" && result.tag === "Ok" && arg?.kind === "array"
        ? { ok: true, values: arg.items }
        : result?.kind === "variant" && result.tag === "Err" && arg?.kind === "string"
          ? { ok: false, code: arg.value, ...(line?.kind === "number" && column?.kind === "number" ? { at: `${line.text}:${column.text}` } : {}) }
          : (() => { throw new Error(`not a result: ${canonical(v)}`) })()
    const limits: Partial<Limits> = Object.fromEntries(LIMITS.flatMap((k) => { const n = field(v, k); return n === undefined ? [] : [[k, limitOf(n)]] }))
    return { name: canonical(v), read, limits, text: text.value, want }
  }

  const limited = parseAll(readFileSync(join(import.meta.dirname, "../../../../test-suite/limits/cases.haus"), "utf8")).map(load)
  it("has cases", () => expect(limited.length).toBeGreaterThan(0))
  it.each(limited)("$name", async ({ read, limits, text, want }) => {
    const failures: string[] = []
    for (const [how, pieces] of splits(text)) {
      let got: Outcome
      try {
        got = { ok: true, values: await read(text, limits, pieces) }
      } catch (e) {
        got = { ok: false, code: errorCode(e) ?? String(e), ...(e instanceof HausSyntaxError ? { at: `${e.line}:${e.column}` } : {}) }
      }
      if (!same(got, want)) failures.push(`${how}: ${show(got)}`)
    }
    expect(failures).toEqual([])
  })
  it.each([
    `{ do: Other, text: "1", result: Ok([1]) }`,
    `{ do: Parse, maxDeep: 1, text: "1", result: Ok([1]) }`,
    `{ do: Parse, text: "1", result: Maybe([1]) }`,
    `{ do: Parse, maxDepth: Other, text: "1", result: Ok([1]) }`,
  ])("refuses %s", (text) => expect(() => load(parse(text))).toThrow(/^not a/))
})
