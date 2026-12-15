/** Deep comparisons for check.ts: a variant's result against the package's. Each returns undefined if equal, else where and how they differ. */
import { isValue } from "../../../typescript/packages/haus/dist/value.js"
import { LightLazyNumber, LightNumber, LightVariant } from "./generic.ts"

type Diff = string | undefined

/**
 * A generic result (today's representation, or a light one: strings, arrays,
 * objects / null-prototype objects / pairs, LightNumber, LightVariant,
 * Uint8Array) against the package's Value: the same value, records with the
 * same fields in the same order.
 */
export const sameGeneric = (x: unknown, ref: { kind: string } & Record<string, unknown>, at = "$", repr = "today"): Diff => {
  const bad = (what: string) => `${at}: ${what}`
  switch (ref.kind) {
    case "string":
      if (repr === "today") return isValue(x) && (x as { kind: string }).kind === "string" && (x as { value: unknown }).value === ref.value ? undefined : bad("string")
      return x === ref.value ? undefined : bad(`string ${JSON.stringify(x)} vs ${JSON.stringify(ref.value)}`)
    case "number": {
      const text = repr === "today"
        ? (isValue(x) && (x as { kind: string }).kind === "number" ? (x as { text: string }).text : undefined)
        : (x instanceof LightNumber || x instanceof LightLazyNumber ? x.text : undefined)
      return text === ref.text ? undefined : bad(`number ${text} vs ${String(ref.text)}`)
    }
    case "bytes": {
      const b = repr === "today" ? (isValue(x) ? (x as { bytes?: Uint8Array }).bytes : undefined) : x
      const rb = ref.bytes as Uint8Array
      return b instanceof Uint8Array && b.length === rb.length && b.every((v, i) => v === rb[i]) ? undefined : bad("bytes")
    }
    case "array": {
      const items = repr === "today" ? (isValue(x) && (x as { kind: string }).kind === "array" ? (x as { items: unknown[] }).items : undefined) : Array.isArray(x) ? x : undefined
      const ri = ref.items as never[]
      if (items === undefined || items.length !== ri.length) return bad("array length")
      for (let i = 0; i < ri.length; i++) {
        const d = sameGeneric(items[i], ri[i]!, `${at}[${i}]`, repr)
        if (d !== undefined) return d
      }
      return undefined
    }
    case "variant": {
      const v = repr === "today" ? (isValue(x) && (x as { kind: string }).kind === "variant" ? (x as { tag: string; args: unknown[] }) : undefined) : x instanceof LightVariant ? x : undefined
      const ra = ref.args as never[]
      if (v === undefined || v.tag !== ref.tag || v.args.length !== ra.length) return bad("variant")
      for (let i = 0; i < ra.length; i++) {
        const d = sameGeneric(v.args[i], ra[i]!, `${at}(${i})`, repr)
        if (d !== undefined) return d
      }
      return undefined
    }
    case "record": {
      const rf = [...(ref.fields as Map<string, never>)]
      let entries: [string, unknown][]
      if (repr === "today") {
        if (!isValue(x) || (x as { kind: string }).kind !== "record") return bad("record")
        entries = [...(x as { fields: Map<string, unknown> }).fields]
      } else if (repr === "pairs") {
        if (!Array.isArray(x)) return bad("record (pairs)")
        entries = []
        for (let i = 0; i < x.length; i += 2) entries.push([x[i] as string, x[i + 1]])
      } else {
        if (typeof x !== "object" || x === null || Array.isArray(x) || x instanceof LightVariant || x instanceof LightNumber || x instanceof LightLazyNumber) return bad("record (object)")
        const proto = Object.getPrototypeOf(x)
        if (repr === "nullproto" ? proto !== null : proto !== Object.prototype) return bad("record prototype")
        entries = Object.keys(x).map((k) => [k, (x as Record<string, unknown>)[k]])
      }
      if (entries.length !== rf.length) return bad(`record of ${entries.length} fields vs ${rf.length}`)
      for (let i = 0; i < rf.length; i++) {
        if (entries[i]![0] !== rf[i]![0]) return bad(`field ${i} is ${JSON.stringify(entries[i]![0])}, not ${JSON.stringify(rf[i]![0])} (order)`)
        const d = sameGeneric(entries[i]![1], rf[i]![1], `${at}.${rf[i]![0]}`, repr)
        if (d !== undefined) return d
      }
      return undefined
    }
  }
  return bad(`unknown kind ${ref.kind}`)
}

/**
 * A typed result against `h.parse`'s: the same objects (prototypes, own keys
 * in order), Maps (entries in order), arrays, bigints, numbers (Object.is),
 * strings, the same singletons (None), and haus Values (Any) compared as
 * values (`sameGeneric`), Uint8Arrays by bytes. Other class instances
 * (std/time) by prototype and own properties.
 */
export const sameTyped = (x: unknown, ref: unknown, at = "$"): Diff => {
  const bad = (what: string) => `${at}: ${what}`
  if (typeof ref !== "object" || ref === null) {
    if (typeof ref === "number") return Object.is(x, ref) ? undefined : bad(`number ${String(x)} vs ${ref}`)
    return x === ref ? undefined : bad(`${typeof x} ${String(x)} vs ${typeof ref} ${String(ref)}`)
  }
  if (typeof x !== "object" || x === null) return bad(`${typeof x} vs object`)
  if (Object.isFrozen(ref) !== Object.isFrozen(x)) return bad("frozen or not")
  if (isValue(ref)) return isValue(x) ? sameGeneric(x, ref as never, at) : bad("not a Value")
  if (Object.getPrototypeOf(x) !== Object.getPrototypeOf(ref)) return bad("prototype")
  if (ref instanceof Map) {
    const a = [...(x as Map<unknown, unknown>)]
    const b = [...ref]
    if (a.length !== b.length) return bad("map size")
    for (let i = 0; i < b.length; i++) {
      if (a[i]![0] !== b[i]![0]) return bad(`map key ${i}`)
      const d = sameTyped(a[i]![1], b[i]![1], `${at}[${JSON.stringify(b[i]![0])}]`)
      if (d !== undefined) return d
    }
    return undefined
  }
  if (ref instanceof Uint8Array) return (x as Uint8Array).length === ref.length && ref.every((v, i) => v === (x as Uint8Array)[i]) ? undefined : bad("bytes")
  if (ref instanceof Date) return (x as Date).getTime() === ref.getTime() ? undefined : bad("date")
  const ka = Reflect.ownKeys(x)
  const kb = Reflect.ownKeys(ref)
  if (ka.length !== kb.length || ka.some((k, i) => k !== kb[i])) return bad(`keys ${ka.map(String).join(",")} vs ${kb.map(String).join(",")}`)
  for (const k of kb) {
    const d = sameTyped((x as Record<string | symbol, unknown>)[k], (ref as Record<string | symbol, unknown>)[k], `${at}.${String(k)}`)
    if (d !== undefined) return d
  }
  return undefined
}
