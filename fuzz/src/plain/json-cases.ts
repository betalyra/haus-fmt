/**
 * The random cases of `json` (../values/json.ts), for each of its forms. Those of `read` are made in two steps: a part of
 * them is what Lean writes for haus values.
 */
import { value as hausValue, type Rng } from "./generate.ts"
import {
  anyJ, badEnvelopeJ, badHausValueJ, envelope, hausJsonJ, hausValueJ, mutateJ, slipJ, nested, NOT_JSON, Obj, parseJ, single, textOf, wrongJ, writeJ, type J, type PlainGen,
} from "./json-gen.ts"
import type { Entry } from "./schema-cases.ts"
import type { Generator } from "./schema-gen.ts"

export type Mode = "write" | "read" | "haus-json-write" | "haus-json-read" | "import"
/** Whether a mode writes JSON (compared as data) rather than reading it (compared by canonical form). */
export const writes = (m: Mode) => m === "write" || m === "haus-json-write"
export const typed = (m: Mode) => m === "write" || m === "read"

export interface JsonCase {
  readonly mode: Mode
  readonly suite: string
  readonly type: string
  readonly text: string
  /** Raw bytes instead of `text` (for input that isn't UTF-8). */
  readonly bytes?: Uint8Array | undefined
  /** It has at most one mistake (`slipJ`), so every runner's error is at the same place. */
  readonly slip?: boolean
}

/** `hausGen`, `plainGen`: a generator for each schema file; `seeds`: haus texts of one value. */
export const jsonCases = (
  r: Rng,
  { entries, hausGen, plainGen, seeds }: { readonly entries: readonly Entry[]; readonly hausGen: ReadonlyMap<string, Generator>; readonly plainGen: ReadonlyMap<string, PlainGen>; readonly seeds: readonly string[] },
) => {
  const pickEntry = () => r.pick(entries)
  const missRate = () => (r.chance(0.55) ? 0 : r.pick([0.03, 0.08, 0.2]))
  const deepness = () => (r.chance(0.04) ? r.pick([8, 30, 60, 100, 126, 200, 254, 300]) : 0)
  const hausFor = (e: { suite: string; type: string }, miss: number) =>
    hausGen.get(e.suite)!.value(r, { ref: e.type }, { miss, maxDepth: r.pick([1, 2, 3, 4, 6]), deep: deepness() })

  /** A haus value of any kind: random, of a random type, a seed, or nested at the depth limit. */
  const anyHaus = (): string => {
    const x = r.next()
    if (x < 0.5) return hausValue(r, 0)
    if (x < 0.75) return hausFor(pickEntry(), 0)
    if (x < 0.9 && seeds.length) return r.pick(seeds)
    const n = r.pick([100, 254, 255, 256, 257])
    const [open, close] = r.pick([["[", "]"], ["{ a: ", " }"], ["Some(", ")"], ["T { a: ", " }"], ["T(1, ", ")"]] as const)
    return open.repeat(n) + r.pick(["1", '"x"', 'x"00"', "[]", "N"]) + close.repeat(n)
  }

  /** Self-describing JSON nested near the JSON limit (4·256 + 2 with the envelope): `T { a: … }` takes four levels. */
  const deepHausJson = (): J => {
    const n = r.pick([254, 255, 256, 257])
    let j: J = { 0: () => new Obj([["_num", "1"]]), 1: () => "x", 2: () => [] as J[] }[r.int(3)]!()
    const shape = r.int(4)
    for (let i = 0; i < n; i++) {
      j = shape === 0 ? new Obj([["_tag", "T"], ["_args", [new Obj([["_rec", new Obj([["a", j]])]])]]])
        : shape === 1 ? new Obj([["_rec", new Obj([["a", j]])]])
        : shape === 2 ? [j]
        : new Obj([["_tag", "S"], ["_args", [j]]])
    }
    return envelope(j)
  }

  // An empty text without a type would be an empty line: a space instead.
  const caseOf = (mode: Mode) => (text: string, e = { suite: "-", type: "-" }): JsonCase => ({ mode, suite: e.suite, type: e.type, text: text === "" && !typed(mode) ? " " : text })

  /** One batch of cases for a mode but `read`. */
  const generate = (mode: Exclude<Mode, "read">, n: number): JsonCase[] => {
    const ofText = caseOf(mode)
    switch (mode) {
      case "write":
        return Array.from({ length: n }, () => {
          const e = pickEntry()
          return ofText(hausFor(e, missRate()), e)
        })
      case "haus-json-write":
        return Array.from({ length: n }, () => ofText(anyHaus()))
      case "haus-json-read":
        return Array.from({ length: n }, () => {
          if (r.chance(0.03)) return ofText(r.pick(NOT_JSON))
          if (r.chance(0.04)) return ofText(textOf(r, deepHausJson(), 0.05))
          const v = single(anyHaus())
          let inner: J = v ? hausValueJ(v) : badHausValueJ(r)
          if (v && r.chance(0.3)) return { ...ofText(writeJ(slipJ(r, envelope(inner)))), slip: true }
          if (r.chance(0.3)) inner = mutateJ(r, inner, badHausValueJ)
          const j = r.chance(0.1) ? badEnvelopeJ(r, inner) : envelope(inner)
          return ofText(textOf(r, j, 0.08))
        })
      case "import":
        return Array.from({ length: n }, () => {
          const x = r.next()
          if (x < 0.06) return ofText(r.pick(NOT_JSON))
          let j: J
          if (x < 0.1) j = nested(r, r.pick([100, 254, 255, 256, 257]), anyJ(r, 4))
          else if (x < 0.25) {
            const v = single(anyHaus())
            j = v ? (r.chance(0.5) ? hausJsonJ(v) : hausValueJ(v)) : anyJ(r)
          } else if (x < 0.4) {
            const e = pickEntry()
            j = plainGen.get(e.suite)!.value(r, { ref: e.type }, { miss: missRate(), maxDepth: 3, deep: 0 })
          } else j = anyJ(r)
          return ofText(textOf(r, j, 0.12))
        })
    }
  }

  /** The haus values for a batch of `n` cases of `read`: Lean writes them as JSON first, some of the cases, and the rest is generated from the type. */
  const readSources = (n: number): JsonCase[] =>
    Array.from({ length: Math.round(n * 0.35) }, () => {
      const e = pickEntry()
      return { mode: "write", suite: e.suite, type: e.type, text: hausFor(e, r.chance(0.8) ? 0 : 0.03) }
    })

  /** `written`: the JSON of each source, where Lean could write it. */
  const readCases = (n: number, sources: readonly JsonCase[], written: readonly (string | undefined)[]): JsonCase[] => {
    const mode = "read"
    const ofText = caseOf(mode)
    const fromLean = sources.length
    const cases: JsonCase[] = []
    for (let i = 0; i < n; i++) {
      const e = i < fromLean ? sources[i]! : pickEntry()
      const w = i < fromLean ? written[i] : undefined
      let j: J | undefined = w === undefined ? undefined : parseJ(w)
      if (j !== undefined && r.chance(0.4)) {
        cases.push({ ...ofText(writeJ(slipJ(r, j)), e), slip: true })
        continue
      }
      if (j !== undefined && r.chance(0.4)) j = mutateJ(r, j, wrongJ)
      if (j === undefined) j = plainGen.get(e.suite)!.value(r, { ref: e.type }, { miss: missRate(), maxDepth: r.pick([1, 2, 3, 4, 6]), deep: deepness() })
      if (r.chance(0.01)) {
        // Not UTF-8.
        const bytes = Buffer.from(writeJ(j), "utf8")
        const at = r.int(bytes.length + 1)
        const bad = r.pick([[0xff], [0x80], [0xc0, 0x80], [0xed, 0xa0, 0x80], [0xf4, 0x90, 0x80, 0x80], [0xef, 0xbb]])
        cases.push({ mode, suite: e.suite, type: e.type, text: "", bytes: Uint8Array.from([...bytes.subarray(0, at), ...bad, ...bytes.subarray(at)]) })
        continue
      }
      cases.push({ mode, suite: e.suite, type: e.type, text: r.chance(0.02) ? r.pick(NOT_JSON) : textOf(r, j, 0.06) })
    }
    return cases
  }
  return { generate, readSources, readCases }
}
