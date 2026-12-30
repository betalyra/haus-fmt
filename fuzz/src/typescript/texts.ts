/**
 * What the TypeScript binding makes of haus text, for ts-runner.ts: the values,
 * those of the stream reader, and the canonical forms.
 */
import { canonical, errorCode, HausSyntaxError, parseAll, parseStream } from "../../../typescript/packages/haus/dist/index.js"

/** An error has its code of spec §17; a crash is at line -1. */
export type Result =
  | { readonly ok: true; readonly json: string }
  | { readonly ok: false; readonly line: number; readonly column: number; readonly reason: string; readonly code?: string }

/** JSON with object keys sorted, so field order doesn't matter. */
function normalize(json: string): string {
  const sort = (x: unknown): unknown =>
    Array.isArray(x) ? x.map(sort)
    : x !== null && typeof x === "object" ? Object.fromEntries(Object.entries(x).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)).map(([k, v]) => [k, sort(v)]))
    : x
  return JSON.stringify(sort(JSON.parse(json)))
}

/** The suite's JSON encoding (test-suite/README.md). */
function suiteJson(v: any): unknown {
  switch (v.kind) {
    case "string": return v.value
    case "number": return { num: v.text }
    case "bytes": return { bytes: Buffer.from(v.bytes).toString("hex") }
    case "array": return v.items.map(suiteJson)
    case "record": return { rec: Object.fromEntries([...v.fields].map(([k, x]: [string, unknown]) => [k, suiteJson(x)])) }
    case "variant": return v.args.length ? { tag: v.tag, args: v.args.map(suiteJson) } : { tag: v.tag }
  }
}

const utf8 = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })

class InvalidUtf8 extends Error {}
/** The text of `bytes`; what the decoder throws isn't mistaken for a mistake of the parser. */
const decoded = (bytes: Uint8Array): string => {
  try {
    return utf8.decode(bytes)
  } catch {
    throw new InvalidUtf8()
  }
}

/** Runs `parse` and turns its outcome into a result; an error that isn't haus's own is a crash. */
function result(parse: () => unknown[], encode: (v: any) => unknown = suiteJson): Result {
  try {
    return { ok: true, json: normalize(JSON.stringify(parse().map(encode))) }
  } catch (e) {
    if (e instanceof HausSyntaxError) return { ok: false, line: e.line, column: e.column, reason: e.reason, code: e.code }
    if (e instanceof InvalidUtf8 || errorCode(e) === "invalid-utf8") return { ok: false, line: 0, column: 0, reason: "invalid UTF-8", code: "invalid-utf8" }
    return { ok: false, line: -1, column: -1, reason: `CRASH: ${e}` }
  }
}

/**
 * The chunks of case `i`, the same in every runner: chunk k has size
 * SIZES[(i + k) % 7], so cuts fall inside escapes, comments and UTF-8 sequences.
 */
export function chunks(bytes: Uint8Array, i: number): Uint8Array[] {
  const SIZES = [1, 2, 3, 5, 8, 13, 64]
  const out: Uint8Array[] = []
  for (let at = 0, k = 0; at < bytes.length; k++) {
    const end = Math.min(bytes.length, at + SIZES[(i + k) % 7]!)
    out.push(bytes.subarray(at, end))
    at = end
  }
  return out
}

/** `parseStream` on the chunks of case `i` (ts-runner.ts `--stream`). */
export async function typescriptStreamed(bytes: Uint8Array, i: number): Promise<Result> {
  const values: unknown[] = []
  let failure: { readonly error: unknown } | undefined
  try {
    for await (const v of parseStream(ReadableStream.from(chunks(bytes, i)))) values.push(v)
  } catch (error) {
    failure = { error }
  }
  return result(() => {
    if (failure !== undefined) throw failure.error
    return values
  })
}

/** `parseAll`. */
export const typescriptParsed = (bytes: Uint8Array): Result => result(() => parseAll(decoded(bytes)))

/** The canonical form (spec §12) of every value. */
export const typescriptCanonical = (bytes: Uint8Array): Result => result(() => parseAll(decoded(bytes)), canonical)
