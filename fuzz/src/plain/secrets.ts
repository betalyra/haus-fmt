/** Which parts of a value stand inside a `Secret`, for the check that no error message shows them (../values/secrets.ts). */
import { parseAll, type Value } from "../../../typescript/packages/haus/dist/index.js"
import { caseRecord, onlyNamed, type Env, type Type } from "./schema-gen.ts"

const secretTypes = new WeakMap<Env, Map<string, boolean>>()

/** Whether a value of `t` can contain a `Secret`. */
export function mentionsSecret(env: Env, t: Type, seen: Set<string> = new Set()): boolean {
  if ("secret" in t) return true
  if ("ref" in t) {
    let memo = secretTypes.get(env)
    if (!memo) secretTypes.set(env, (memo = new Map()))
    if (memo.has(t.ref)) return memo.get(t.ref)!
    if (seen.has(t.ref)) return false
    // A "no" inside another type's search may only mean that the search is on its way there: it isn't remembered.
    const whole = seen.size === 0
    seen.add(t.ref)
    const r = mentionsSecret(env, env.get(t.ref)!, seen)
    if (r || whole) memo.set(t.ref, r)
    return r
  }
  if ("array" in t) return mentionsSecret(env, t.array, seen)
  if ("map" in t) return mentionsSecret(env, t.map, seen)
  if ("maybe" in t) return mentionsSecret(env, t.maybe, seen)
  if ("record" in t) return t.record.fields.some((f) => mentionsSecret(env, f.type, seen))
  if ("variant" in t) {
    return t.variant.cases.some(({ payload: p }) =>
      p === "none" ? false
      : "positional" in p ? p.positional.some((x) => mentionsSecret(env, x, seen))
      : onlyNamed(p) ? mentionsSecret(env, p.named, seen)
      : p.record.fields.some((f) => mentionsSecret(env, f.type, seen)))
  }
  return false
}

/** Another string of the same shape: each letter and digit shifted by one (a digit never to 0, so a number stays one). */
export const disguise = (s: string): string =>
  s.replace(/[a-zA-Z0-9]/g, (c) => {
    if (c >= "0" && c <= "9") return c === "9" ? "1" : String.fromCharCode(c.charCodeAt(0) + 1)
    if (c === "z") return "a"
    if (c === "Z") return "A"
    return String.fromCharCode(c.charCodeAt(0) + 1)
  })

/**
 * The strings, numbers and keys at secret places of a case's value (at least
 * 5 characters, so that they don't turn up in a message by chance). A string
 * that is also a key of a `Map` on the way to a secret is left out: that key
 * is public (an error inside the secret names it in its path, §15), so seeing
 * it proves nothing.
 */
export function secretParts(env: Env, type: string, text: string): string[] {
  let v: Value
  try {
    const vs = parseAll(text)
    if (vs.length !== 1) return []
    v = vs[0]!
  } catch {
    return []
  }
  const out = new Set<string>()
  const shown = new Set<string>()
  const all = (x: Value): void => {
    if (x.kind === "string") out.add(x.value)
    else if (x.kind === "number") out.add(x.text)
    else if (x.kind === "array") x.items.forEach(all)
    else if (x.kind === "record") for (const [k, y] of x.fields) (out.add(k), all(y))
    else if (x.kind === "variant") x.args.forEach(all)
  }
  const walk = (t: Type, x: Value, depth: number): void => {
    if (depth > 300) return
    if ("secret" in t) return all(x)
    if ("ref" in t) return walk(env.get(t.ref)!, x, depth + 1)
    if ("array" in t && x.kind === "array") return x.items.forEach((y) => walk(t.array, y, depth + 1))
    if ("map" in t && x.kind === "record") {
      for (const [k, y] of x.fields) (shown.add(k), walk(t.map, y, depth + 1))
      return
    }
    if ("maybe" in t && x.kind === "variant") return x.args.forEach((y) => walk(t.maybe, y, depth + 1))
    const fields = (fs: RecordFields, y: Value | undefined) => {
      if (y?.kind === "record") for (const f of fs) if (y.fields.has(f.key)) walk(f.type, y.fields.get(f.key)!, depth + 1)
    }
    if ("record" in t) return fields(t.record.fields, x)
    if ("variant" in t && x.kind === "variant") {
      const p = t.variant.cases.find((k) => k.tag === x.tag)?.payload
      if (p === undefined || p === "none") return
      if (!("positional" in p)) return fields(caseRecord(env, p).fields, x.args[0])
      p.positional.forEach((pt, i) => x.args[i] !== undefined && walk(pt, x.args[i]!, depth + 1))
    }
  }
  walk({ ref: type }, v, 0)
  return [...out].filter((x) => [...x].length >= 5 && !shown.has(x))
}

type RecordFields = readonly { readonly key: string; readonly type: Type }[]
