/** How well data fits the types it could have, by a real check with each of them. */
import { checkData, uncheckedArr, type CheckIssue, type Value } from "@haus-fmt/haus/internal"
import type { OfferedType } from "./protocol.js"
import type { Compiled } from "./schemas.js"

/** A type a data file could have. */
export interface Candidate {
  readonly schema: Compiled
  /** Its name in `schema`. */
  readonly name: string
  readonly offered: Omit<OfferedType, "fit" | "errors" | "unlisted">
}

export interface Fit extends Pick<OfferedType, "fit" | "errors" | "unlisted"> {}
export interface Ranked extends Fit {
  readonly candidate: Candidate
}

export const RANK_LIMITS = {
  /** How much of the data is checked with each type, in characters: of a longer stream or array, the first items up to this. */
  data: 256 * 1024,
  /** How long all the checks may take together, in ms: the types after that are listed unchecked. */
  time: 3000,
} as const

/** The first of `values` up to `max` characters of text, and at least one. */
function firstOf(values: readonly Value[], max: number): readonly Value[] {
  const from = values[0]?.start ?? 0
  const n = values.findIndex((v) => (v.end ?? 0) - from > max)
  return n < 0 ? values : values.slice(0, Math.max(1, n))
}

/** What is checked of a file: all of it, or the first items of a long stream or array. */
export function sampleOf(values: readonly Value[], max: number = RANK_LIMITS.data): readonly Value[] {
  const first = firstOf(values, max)
  const [only] = first
  if (first.length !== 1 || only!.kind !== "array") return first
  const items = firstOf(only!.items, max)
  return items.length === only!.items.length ? first : [Object.assign(uncheckedArr(items), { start: only!.start, end: only!.end })]
}

const SHAPE: ReadonlySet<string> = new Set(["type-mismatch", "not-one-value", "unknown-tag", "wrong-payload"])
const UNLISTED: ReadonlySet<string> = new Set(["unlisted-field", "unknown-field", "unlisted-tag"])

/**
 * Whether the type is about other data: no value has its shape, or it knows
 * none of the first one's fields, nor its tag. An open type accepts such data
 * without an error (a record whose fields are all optional, say), and says
 * nothing about it.
 */
function isOther(values: readonly Value[], stream: boolean, issues: readonly CheckIssue[]): boolean {
  const depth = stream ? 1 : 0
  const at = (n: number) => issues.filter((i) => (i.steps?.length ?? 0) === n)
  const whole = at(depth)
  if (whole.filter((i) => SHAPE.has(i.code)).length >= (stream ? Math.max(1, Math.min(values.length, 200)) : 1)) return true
  const [first] = values
  if (first?.kind === "variant") return whole.some((i) => i.code === "unlisted-tag" && (!stream || i.steps![0] === 0))
  if (first?.kind !== "record" || first.fields.size === 0) return false
  return at(depth + 1).filter((i) => UNLISTED.has(i.code) && (!stream || i.steps![0] === 0)).length === first.fields.size
}

/** Checks `values` (with their places) with a type. */
export function fitOf(values: readonly Value[], { schema, name }: Pick<Candidate, "schema" | "name">): Fit {
  const issues = checkData(schema.schema, name, values)
  const errors = issues.filter((i) => i.severity === "error").length
  const other = isOther(values, schema.file.definition(name)?.template.stream === true, issues)
  return { fit: other ? "other" : errors === 0 ? "fits" : "errors", errors, unlisted: issues.filter((i) => UNLISTED.has(i.code)).length }
}

const ORDER = { fits: 0, errors: 1, unchecked: 2, other: 3 }
/** The best fit first: the fewest errors, then the fewest names that the type doesn't list. */
export const byFit = (a: Fit, b: Fit): number => ORDER[a.fit] - ORDER[b.fit] || a.errors - b.errors || a.unlisted - b.unlisted

/** Checks the data with each candidate, for as long as there is time. The best fit first, in the given order where they are alike. */
export function* rank(values: readonly Value[], candidates: readonly Candidate[], time: number = RANK_LIMITS.time): Generator<void, Ranked[], void> {
  const until = performance.now() + time
  const ranked: Ranked[] = []
  for (const candidate of candidates) {
    ranked.push({ candidate, ...(performance.now() > until ? { fit: "unchecked" as const, errors: 0, unlisted: 0 } : fitOf(values, candidate)) })
    yield
  }
  return ranked.sort(byFit)
}
