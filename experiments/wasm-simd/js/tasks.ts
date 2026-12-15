/**
 * What the TypeScript and JSON sides of tasks (c) and (d) do, shared by the
 * correctness check and the benchmark: the paths read, reading them from a
 * Value or a JS value, and the numbers of `geometry` as a Float64Array.
 */
import type { Value } from "@haus-fmt/haus/internal"
import { join } from "node:path"
import { HausWasm, type Path } from "./haus-wasm.ts"

export const DIST = join(import.meta.dirname, "..", "dist")
export const VARIANTS = ["scalar", "autovec", "simd", "simd-digits"] as const
export type Variant = (typeof VARIANTS)[number]
export const loadVariant = (v: Variant): HausWasm => HausWasm.load(v, join(DIST, `${v}.wasm`))

/** Where in the leaves (in document order) the paths read are: a few fields, spread over the document. */
const AT = [0.1, 0.4, 0.7, 0.95]

const pick = <A>(all: readonly A[]): A[] => [...new Set(AT.map((f) => Math.floor(f * all.length)))].filter((i) => i < all.length).map((i) => all[i]!)

/** The paths of a few scalar values of a haus value (keys of records, and of `Tag { … }`'s record; indexes of arrays and arguments). */
export const hausPaths = (root: Value): Path[] => {
  const leaves: Path[] = []
  const walk = (v: Value, path: (string | number)[]): void => {
    switch (v.kind) {
      case "record":
        for (const [k, x] of v.fields) walk(x, [...path, k])
        return
      case "array":
        v.items.forEach((x, i) => walk(x, [...path, i]))
        return
      case "variant": {
        if (v.args.length === 0) leaves.push(path)
        else if (v.args.length === 1 && v.args[0]!.kind === "record") for (const [k, x] of v.args[0]!.fields) walk(x, [...path, k])
        else v.args.forEach((x, i) => walk(x, [...path, i]))
        return
      }
      default:
        leaves.push(path)
    }
  }
  walk(root, [])
  return pick(leaves)
}

/** The value at `path` (as `lookup` in WebAssembly reads it). */
export const hausGet = (root: Value, path: Path): Value | undefined => {
  let v: Value | undefined = root
  for (const seg of path) {
    if (v === undefined) return undefined
    if (typeof seg === "number") v = v.kind === "array" ? v.items[seg] : v.kind === "variant" ? v.args[seg] : undefined
    else {
      const rec: Value | undefined = v.kind === "variant" && v.args.length === 1 && v.args[0]!.kind === "record" ? v.args[0] : v
      v = rec?.kind === "record" ? rec.fields.get(seg) : undefined
    }
  }
  return v
}

/** A Value as `HausWasm.parseLoose` gives it (plain JS objects), for checking it. */
export const looseOf = (v: Value): unknown => {
  switch (v.kind) {
    case "number": return Number(v.text)
    case "string": return v.value
    case "bytes": return v.bytes
    case "array": return v.items.map(looseOf)
    case "record": return Object.fromEntries([...v.fields].map(([k, x]) => [k, looseOf(x)]))
    case "variant": return v.args.length === 0 ? v.tag : { _tag: v.tag, _args: v.args.map(looseOf) }
  }
}

/** The paths of a few primitive values of a JSON value, picked the same way. */
export const jsonPaths = (root: unknown): Path[] => {
  const leaves: Path[] = []
  const walk = (v: unknown, path: (string | number)[]): void => {
    if (Array.isArray(v)) v.forEach((x, i) => walk(x, [...path, i]))
    else if (typeof v === "object" && v !== null) for (const [k, x] of Object.entries(v)) walk(x, [...path, k])
    else leaves.push(path)
  }
  walk(root, [])
  return pick(leaves)
}

export const jsonGet = (root: unknown, path: Path): unknown => {
  let v: unknown = root
  for (const seg of path) {
    if (typeof v !== "object" || v === null) return undefined
    v = (v as Record<string | number, unknown>)[seg]
  }
  return v
}

// ── (d): the numbers of `geometry` into a Float64Array ──────────

let scratch = new Float64Array(1 << 16)
let used = 0
const push = (x: number): void => {
  if (used === scratch.length) {
    const bigger = new Float64Array(scratch.length * 2)
    bigger.set(scratch)
    scratch = bigger
  }
  scratch[used++] = x
}
const done = (): Float64Array => scratch.slice(0, used)

const walkHaus = (v: Value): void => {
  switch (v.kind) {
    case "number": push(Number(v.text)); return
    case "array": for (const x of v.items) walkHaus(x); return
    case "record": for (const x of v.fields.values()) walkHaus(x); return
    case "variant": for (const x of v.args) walkHaus(x); return
    default:
  }
}
const hausGeometryOf = (root: Value): void => {
  const g = root.kind === "record" ? root.fields.get("geometry") : undefined
  if (g === undefined) throw new Error("no field geometry")
  walkHaus(g)
}

/** From a haus Value: every number in the field `geometry` (Number of its literal). */
export const hausGeometry = (root: Value): Float64Array => {
  used = 0
  hausGeometryOf(root)
  return done()
}

/** The same for each value of a stream, into one column. */
export const hausGeometryAll = (roots: readonly Value[]): Float64Array => {
  used = 0
  for (const r of roots) hausGeometryOf(r)
  return done()
}

const walkJs = (v: unknown): void => {
  if (typeof v === "number") push(v)
  else if (Array.isArray(v)) for (const x of v) walkJs(x)
  else if (typeof v === "object" && v !== null) for (const x of Object.values(v)) walkJs(x)
}
const jsGeometryOf = (root: unknown): void => {
  const g = (root as { geometry?: unknown }).geometry
  if (g === undefined) throw new Error("no property geometry")
  walkJs(g)
}

/** From a JS value (JSON.parse's, or h.parse's typed value): every number in its property `geometry`. */
export const jsGeometry = (root: unknown): Float64Array => {
  used = 0
  jsGeometryOf(root)
  return done()
}

/** The same for each value of an array (JSON's corpus) or a stream, into one column. */
export const jsGeometryAll = (roots: readonly unknown[]): Float64Array => {
  used = 0
  for (const r of roots) jsGeometryOf(r)
  return done()
}

export const sameFloats = (a: Float64Array, b: Float64Array): boolean => a.length === b.length && a.every((x, i) => Object.is(x, b[i]))
