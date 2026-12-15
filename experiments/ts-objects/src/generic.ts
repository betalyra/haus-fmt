/**
 * The generic parse (text → a value tree, no schema) with the experiment's
 * switches: a copy of typescript/packages/haus/src/parser.ts `readValue`,
 * driven by the copied Reader (reader.ts).
 *
 *   T1  scan       strings and identifiers found by a class-table loop, returned as slices (Reader flag)
 *   T2  keyCache   one cached, internalized string per distinct key and tag (Reader flag)
 *   T3  values     "today": the package's Value classes (records as Map, a wrapper per value, size and depth per container)
 *                  "obj": light values: strings as JS strings, arrays as JS arrays, records as plain objects `{}`,
 *                         numbers as a small object holding the exact text, variants as { tag, args }, bytes as Uint8Array
 *                  "nullproto": as "obj", records as Object.create(null)
 *                  "pairs": as "obj", records as flat arrays [k0, v0, k1, v1, …]
 *   T4  numbers    "text": the normalized text, made when read (today); "lazy": the source span, the text made on
 *                  first access; "eager": the text and its binary64 value (Number(text)), to measure that cost
 *   T6  keyReuse   each place in the tree (a "site": a field of a record, the items of an array) remembers the
 *                  key list of the last record read there; the next record's keys are compared in place with it
 *                  and its strings reused, no key scanned or made (V8's JSON.parse "map feedback")
 *   T7  factory    ("obj" only) fields buffered, the object made at the closing brace by a function per key list,
 *                  `b => ({ k0: b[0], k1: b[1], … })`, one hidden class per key list
 *
 * Errors: the same codes and positions as the package's parser (check.ts compares them).
 */
import { checkWellFormed, HausSyntaxError, locate, START } from "../../../typescript/packages/haus/dist/errors.js"
import { uncheckedArr, uncheckedBytes, uncheckedNum, uncheckedRec, uncheckedStr, uncheckedVariant } from "../../../typescript/packages/haus/dist/value.js"
import { ARGS, ARRAY, BYTES, CLOSE_ARGS, CLOSE_ARRAY, DEFAULT_LIMITS, NUMBER, PAYLOAD_RECORD, Reader, RECORD, STRING, type Flags } from "./reader.ts"

export interface GenericConfig {
  readonly flags: Flags
  readonly values: "today" | "obj" | "nullproto" | "pairs"
  readonly numbers: "text" | "lazy" | "eager"
  readonly keyReuse: boolean
  readonly factory: boolean
}

// ── numbers (T4) ─────────────────────────────────────────────

/** The prototype of the package's number values (class NumberNode, not exported): a lazy or eager number made here is a `Value` too (`isValue`, `size`, `depth`). */
const NUMBER_PROTO = Object.getPrototypeOf(uncheckedNum("0")) as object

/** T4 lazy, today's representation: the source span; `text` made on first access. Keeps the whole document alive. */
class LazyNumber {
  readonly kind: "number"
  readonly src: string | undefined
  readonly s: number
  readonly e: number
  t: string | undefined
  constructor(src: string | undefined, s: number, e: number, t: string | undefined) {
    this.kind = "number"
    this.src = src
    this.s = s
    this.e = e
    this.t = t
  }
  get text(): string {
    let t = this.t
    if (t === undefined) t = this.t = this.src!.slice(this.s, this.e)
    return t
  }
}
Object.setPrototypeOf(LazyNumber.prototype, NUMBER_PROTO)

/** T4 eager, today's representation: the text and its binary64 value. */
class EagerNumber {
  readonly kind: "number"
  readonly text: string
  readonly value: number
  constructor(text: string) {
    this.kind = "number"
    this.text = text
    this.value = Number(text)
  }
}
Object.setPrototypeOf(EagerNumber.prototype, NUMBER_PROTO)

/** T3: a light number (text made when read, or eagerly with its value). */
export class LightNumber {
  readonly text: string
  readonly value: number | undefined
  constructor(text: string, value: number | undefined) {
    this.text = text
    this.value = value
  }
}

/** T3 + T4 lazy: a light number holding its span. */
export class LightLazyNumber {
  readonly src: string | undefined
  readonly s: number
  readonly e: number
  t: string | undefined
  constructor(src: string | undefined, s: number, e: number, t: string | undefined) {
    this.src = src
    this.s = s
    this.e = e
    this.t = t
  }
  get text(): string {
    let t = this.t
    if (t === undefined) t = this.t = this.src!.slice(this.s, this.e)
    return t
  }
}

/** T3: a light variant. */
export class LightVariant {
  readonly tag: string
  readonly args: readonly unknown[]
  constructor(tag: string, args: readonly unknown[]) {
    this.tag = tag
    this.args = args
  }
}

const NO_ARGS: readonly unknown[] = Object.freeze([])

// ── key lists and sites (T6, T7) ─────────────────────────────

/** How a key can be matched in place (`Reader.keyMatches`): 0 not at all (it has `"` or `\`), 1 quoted only, 2 bare or quoted. */
const matchKind = (k: string): number => {
  let bare = k.length > 0
  for (let i = 0; i < k.length; i++) {
    const c = k.charCodeAt(i)
    if (c === 0x22 || c === 0x5c) return 0
    if (!((c >= 97 && c <= 122) || c === 95 || (i > 0 && ((c >= 65 && c <= 90) || (c >= 48 && c <= 57))))) bare = false
  }
  return bare ? 2 : 1
}

/** A record's keys in order. Canonical ones (one per distinct list, `canonical`) carry their object factory (T7). */
class KeyList {
  readonly keys: string[] = []
  readonly kinds: number[] = []
  /** While built: the keys as a set, once there are more than 8 (the duplicate check). */
  set: Set<string> | undefined = undefined
  factory: ((b: readonly unknown[]) => object) | null | undefined = undefined
  push(k: string): void {
    this.keys.push(k)
    this.kinds.push(matchKind(k))
    if (this.set !== undefined) this.set.add(k)
    else if (this.keys.length > 8) this.set = new Set(this.keys)
  }
  has(k: string): boolean {
    return this.set !== undefined ? this.set.has(k) : this.keys.indexOf(k) !== -1
  }
  /** A new list of the first `n` keys. */
  prefix(n: number): KeyList {
    const l = new KeyList()
    for (let i = 0; i < n; i++) l.push(this.keys[i]!)
    return l
  }
}

const EMPTY = new KeyList()

/** One canonical KeyList per distinct key list (by its keys joined), for T7's factories. */
const CANONICAL = new Map<string, KeyList>()
const canonical = (l: KeyList): KeyList => {
  const id = l.keys.join("\u0000")
  const known = CANONICAL.get(id)
  if (known !== undefined) return known
  l.set = undefined
  CANONICAL.set(id, l)
  return l
}

/** The object factory of a canonical key list: `b => ({ k0: b[0], … })`; null beyond 128 keys (a plain loop then). */
const factoryOf = (l: KeyList): ((b: readonly unknown[]) => object) | null => {
  if (l.factory !== undefined) return l.factory
  const props = l.keys.map((k, i) => `${k === "__proto__" ? '["__proto__"]' : JSON.stringify(k)}: b[${i}]`)
  l.factory = l.keys.length > 128 ? null : (new Function("b", `return { ${props.join(", ")} }`) as (b: readonly unknown[]) => object)
  return l.factory
}

/** A place in the tree (T6): the key list of the last record read there, and the sites of its fields and items. */
class Site {
  list: KeyList | undefined = undefined
  fields: (Site | undefined)[] = []
  item: Site | undefined = undefined
}

const fieldSite = (s: Site, i: number): Site => {
  let f = s.fields[i]
  if (f === undefined) {
    while (s.fields.length < i) s.fields.push(undefined)
    f = s.fields[i] = new Site()
  }
  return f
}
const itemSite = (s: Site): Site => (s.item ??= new Site())

/** Duplicate checks by representation, reused (`Reader.key` asks `has` before reading the colon, as the package does). */
const objSeen = { o: {} as object, has(k: string): boolean { return Object.hasOwn(this.o, k) } }
const nullSeen = { o: {} as object, has(k: string): boolean { return k in this.o } }
/** No key seen: while T6 matches, keys can't repeat. */
const NEVER = { has: (_k: string): boolean => false }

const defineOwn = (o: Record<string, unknown>, k: string, v: unknown): void => {
  Object.defineProperty(o, k, { value: v, writable: true, enumerable: true, configurable: true })
}

// ── the parser ───────────────────────────────────────────────

export const makeGeneric = (cfg: GenericConfig): ((text: string) => unknown) => makeReaders(cfg).parse

/** The value at the reader's position, as the package's `readValue` reads it (for `Any` in typed.ts), with the reader's own flags. */
export const anyReader = (): ((r: Reader) => unknown) => {
  const { readValue, root } = makeReaders({ flags: { scan: false, keyCache: false }, values: "today", numbers: "text", keyReuse: false, factory: false })
  return (r) => readValue(r, root)
}

const makeReaders = (cfg: GenericConfig) => {
  const { flags, values, numbers, keyReuse, factory } = cfg
  const today = values === "today"
  const root = new Site()
  /** Per depth, a reusable buffer of field values (T7). */
  const buffers: unknown[][] = []

  const readValue = (r: Reader, site: Site): unknown => {
    switch (r.next()) {
      case RECORD: return readRecord(r, site)
      case ARRAY: return readArray(r, site)
      case STRING: return today ? uncheckedStr(r.string()) : r.string()
      case NUMBER: return readNumber(r)
      case BYTES: return today ? uncheckedBytes(r.bytes()) : r.bytes()
      default: return readVariantAfter(r, r.tag(), site)
    }
  }

  const readNumber = (r: Reader): unknown => {
    if (numbers === "lazy") {
      if (r.plainSpan()) return today ? new LazyNumber(r.src, r.numStart, r.pos, undefined) : new LightLazyNumber(r.src, r.numStart, r.pos, undefined)
      const t = r.number()
      return today ? new LazyNumber(undefined, 0, 0, t) : new LightLazyNumber(undefined, 0, 0, t)
    }
    const t = r.number()
    if (numbers === "eager") return today ? new EagerNumber(t) : new LightNumber(t, Number(t))
    return today ? uncheckedNum(t) : new LightNumber(t, undefined)
  }

  const readArray = (r: Reader, site: Site): unknown => {
    r.openList()
    const items: unknown[] = []
    const s = keyReuse ? itemSite(site) : site
    while (r.more(CLOSE_ARRAY)) {
      items.push(readValue(r, s))
      r.endItem(CLOSE_ARRAY)
    }
    return today ? uncheckedArr(items as never) : items
  }

  const readVariantAfter = (r: Reader, tag: string, site: Site): unknown => {
    switch (r.payload(tag)) {
      case ARGS: {
        const args: unknown[] = []
        const s = keyReuse ? itemSite(site) : site
        do {
          args.push(readValue(r, s))
          r.endItem(CLOSE_ARGS)
        } while (r.more(CLOSE_ARGS))
        return today ? uncheckedVariant(tag, args as never) : new LightVariant(tag, args)
      }
      case PAYLOAD_RECORD: {
        const arg = readValue(r, keyReuse ? itemSite(site) : site)
        return today ? uncheckedVariant(tag, [arg] as never) : new LightVariant(tag, [arg])
      }
      default:
        return today ? uncheckedVariant(tag) : new LightVariant(tag, NO_ARGS)
    }
  }

  /** The record at `{`, in one of the representations; with T6, keys matched against the site's last key list. */
  const readRecord = (r: Reader, site: Site): unknown => {
    r.openRecord()
    const depth = r.depth
    // The container, and how a field is added to it.
    let map: Map<string, unknown> | undefined
    let obj: Record<string, unknown> | undefined
    let pairs: unknown[] | undefined
    let buf: unknown[] | undefined
    let seen: { has(k: string): boolean }
    if (today) seen = map = new Map()
    else if (values === "pairs") seen = NEVER // replaced below: pairs check against the key list
    else if (factory) {
      buf = buffers[depth] ??= []
      buf.length = 0
      seen = NEVER
    } else if (values === "nullproto") {
      obj = Object.create(null) as Record<string, unknown>
      seen = nullSeen
    } else {
      obj = {}
      seen = objSeen
    }
    if (values === "pairs") pairs = []

    const prev = keyReuse ? site.list : undefined
    // T6: while the keys match the site's last list, `list` is that list and nothing is built.
    let matching = prev !== undefined
    // The key list of this record, built when it isn't the site's (needed by T6, T7 and the pairs' duplicate check).
    const needList = keyReuse || factory || values === "pairs"
    let list: KeyList | undefined = matching ? prev : needList ? new KeyList() : undefined
    if (list !== undefined && !matching && (factory || values === "pairs")) seen = list
    let i = 0
    for (;;) {
      let key: string | undefined
      if (matching && i < prev!.keys.length && prev!.kinds[i]! !== 0 && r.keyMatches(prev!.keys[i]!, prev!.kinds[i] === 2)) key = prev!.keys[i]!
      else {
        if (obj !== undefined) (seen as typeof objSeen).o = obj
        if (matching && i === prev!.keys.length) {
          // Every key of the site's list matched: the record is that list if it ends here.
          key = r.key(factory || values === "pairs" ? prev! : seen)
          if (key === undefined) break
        } else key = undefined
        if (matching) {
          // The first key that differs: the list so far, then the usual path.
          list = prev!.prefix(i)
          matching = false
          if (factory || values === "pairs") seen = list
        }
        if (key === undefined) {
          key = r.key(seen)
          if (key === undefined) break
        }
        list?.push(key)
      }
      const value = readValue(r, keyReuse ? fieldSite(site, i) : site)
      if (map !== undefined) map.set(key, value)
      else if (buf !== undefined) buf.push(value)
      else if (pairs !== undefined) pairs.push(key, value)
      else if (key === "__proto__") defineOwn(obj!, key, value)
      else obj![key] = value
      r.endField()
      i++
    }
    if (keyReuse && list !== undefined) site.list = list !== prev && factory ? canonical(list) : list
    if (map !== undefined) return uncheckedRec(map)
    if (pairs !== undefined) return pairs
    if (buf !== undefined) {
      const l = list === prev && list !== undefined && list.factory !== undefined ? list : canonical(list ?? EMPTY)
      if (keyReuse) site.list = l
      const make = factoryOf(l)
      if (make !== null) return make(buf)
      const o: Record<string, unknown> = {}
      l.keys.forEach((k, j) => (k === "__proto__" ? defineOwn(o, k, buf[j]) : (o[k] = buf[j])))
      return o
    }
    return obj
  }

  const parse = (text: string): unknown => {
    checkWellFormed(text)
    const r = new Reader(text, START, DEFAULT_LIMITS, false, flags)
    const out: unknown[] = []
    r.begin()
    if (!r.atEnd()) {
      do out.push(r.guarded(() => readValue(r, root)))
      while (r.nextTop())
    }
    if (out.length !== 1) {
      const end = locate(text, text.length, START)
      throw new HausSyntaxError(`expected exactly one value, found ${out.length}`, end.offset, end.line, end.column, "not-one-value", { expected: "one value", found: `${out.length} values` })
    }
    return out[0]
  }
  return { parse, readValue, root }
}

const off = { scan: false, keyCache: false }
const base: GenericConfig = { flags: off, values: "today", numbers: "text", keyReuse: false, factory: false }

/** The generic variants measured (bench.ts, check.ts). */
export const GENERIC_VARIANTS: Readonly<Record<string, GenericConfig>> = {
  "base": base,
  "T1 scan": { ...base, flags: { scan: true, keyCache: false } },
  "T2 key cache": { ...base, flags: { scan: false, keyCache: true } },
  "T6 key reuse": { ...base, keyReuse: true },
  "T4 lazy numbers": { ...base, numbers: "lazy" },
  "T4 eager numbers": { ...base, numbers: "eager" },
  "T3 light, {}": { ...base, values: "obj" },
  "T3 light, null-proto": { ...base, values: "nullproto" },
  "T3 light, pairs": { ...base, values: "pairs" },
  "T7 factory (on T3 {})": { ...base, values: "obj", factory: true },
  "API-compatible: T1+T2+T6+T4 lazy": { ...base, flags: { scan: true, keyCache: true }, keyReuse: true, numbers: "lazy" },
  "all but T7: T1+T2+T3{}+T4 lazy+T6": { flags: { scan: true, keyCache: true }, values: "obj", numbers: "lazy", keyReuse: true, factory: false },
  "all: T1+T2+T3{}+T4 lazy+T6+T7": { flags: { scan: true, keyCache: true }, values: "obj", numbers: "lazy", keyReuse: true, factory: true },
}
