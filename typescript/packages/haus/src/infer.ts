/**
 * Shape inference: derive a schema from example data.
 *
 * Every position in the data (root, a record field, an array element, a
 * variant's payload field) gets one `Shape` that accumulates every value seen
 * there. `Person { type: Engineer }` and `Person { type: Designer }` both feed
 * the shape of `Person.type`, which then prints as `< Engineer | Designer >`.
 */
import { BARE_KEY, overBytes, quoteText } from "./chars.js"
import { formatShownPath } from "./errors.js"
import { escaped } from "./format.js"
import { Result } from "./result.js"
import { MAX_SCHEMA_BYTES } from "./schema-file.js"
import { checkStdTime, isStdTimeType, STD_TIME_TYPES, type StdTimeType } from "./std-time.js"
import type { HRecord, Value } from "./value.js"

export class Shape {
  /**
   * Set once this shape has been merged into another one (union-find): the
   * shape that now holds its information. Read shapes through `resolve`.
   */
  link: Shape | undefined
  /** How many values were seen at this position. */
  occurrences = 0
  strings = 0
  bytes = 0
  numbers = 0
  /** Some number had a fraction or exponent. */
  decimal = false
  /** Some number was a whole number. */
  integer = false
  arrays = 0
  element: Shape | undefined
  records: RecordShape | undefined
  readonly variants = new Map<string, VariantShape>()
}

export class RecordShape {
  count = 0
  readonly fields = new Map<string, { shape: Shape; count: number }>()
}

export class VariantShape {
  count = 0
  /** Record payload (`Tag { … }`), if any occurrence had one. */
  record: RecordShape | undefined
  /** Positional payload (`Tag(a, b)`), one shape per argument. */
  readonly positional: Shape[] = []
  /** The numbers of positional arguments seen (`Tag(a)` and `Tag(a, b)` give 1 and 2). */
  readonly arities = new Set<number>()
  /** Some occurrence had no payload. */
  bare = false
  /** For a std/time or std/uuid tag, whether every occurrence had one valid string argument. */
  validStd = true
}

/** The shape that currently holds `shape`'s information (after merges). */
export const resolve = (shape: Shape): Shape => {
  let root = shape
  while (root.link) root = root.link
  // Path compression: later lookups take one step.
  for (let s = shape; s.link && s.link !== root; ) {
    const next: Shape = s.link
    s.link = root
    s = next
  }
  return root
}

/**
 * Merge two shapes into one, e.g. the shape of a `Comment` and of the
 * `Comment`s in its replies. Shapes can form cycles, so this is union-find:
 * `b` is linked to `a` before their contents are merged, and a pair whose
 * shapes are already one is skipped. Every shape is merged away at most once
 * and its contents are moved once, so all merges together are linear in the
 * number of shapes (no blowup however the data nests). A work list instead of
 * recursion keeps deep shapes off the call stack.
 */
const union = (x: Shape, y: Shape): Shape => {
  const pending: [Shape, Shape][] = [[x, y]]
  while (pending.length > 0) {
    const [p, q] = pending.pop()!
    const a = resolve(p)
    const b = resolve(q)
    if (a === b) continue
    b.link = a
    a.occurrences += b.occurrences
    a.strings += b.strings
    a.bytes += b.bytes
    a.numbers += b.numbers
    a.decimal ||= b.decimal
    a.integer ||= b.integer
    a.arrays += b.arrays
    if (b.element) {
      if (a.element) pending.push([a.element, b.element])
      else a.element = b.element
    }
    if (b.records) {
      if (a.records) mergeRecords(a.records, b.records, pending)
      else a.records = b.records
    }
    for (const [tag, vb] of b.variants) {
      const va = a.variants.get(tag)
      if (!va) {
        a.variants.set(tag, vb)
        continue
      }
      va.count += vb.count
      va.bare ||= vb.bare
      va.validStd &&= vb.validStd
      for (const n of vb.arities) va.arities.add(n)
      if (vb.record) {
        if (va.record) mergeRecords(va.record, vb.record, pending)
        else va.record = vb.record
      }
      vb.positional.forEach((shape, i) => {
        const existing = va.positional[i]
        if (existing) pending.push([existing, shape])
        else va.positional[i] = shape
      })
    }
  }
  return resolve(x)
}

const mergeRecords = (a: RecordShape, b: RecordShape, pending: [Shape, Shape][]) => {
  a.count += b.count
  for (const [key, eb] of b.fields) {
    const ea = a.fields.get(key)
    if (!ea) {
      a.fields.set(key, eb)
      continue
    }
    ea.count += eb.count
    pending.push([ea.shape, eb.shape])
  }
}

export interface Inference {
  /** The shape shared by all top-level values. */
  readonly root: Shape
  /** How many top-level values there were. */
  readonly documents: number
  /** The shape of the position each value sits at (read it through `resolve`). */
  readonly shapeOf: WeakMap<Value, Shape>
}

/** Tags that nest in themselves without making a type recursive (`Some(Some(1))`, `Ok(Ok(1))`). */
const NOT_RECURSIVE = new Set(["None", "Some", "True", "False", "Ok", "Err"])

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
const isStdTag = (tag: string): boolean => tag === "Uuid" || isStdTimeType(tag)
const isValidStd = (tag: string, text: string): boolean =>
  tag === "Uuid" ? UUID_PATTERN.test(text) : checkStdTime(tag as StdTimeType, text) === undefined

const matchesKind = (s: Shape, kind: Value["kind"]): boolean => {
  switch (kind) {
    case "string": return s.strings > 0
    case "bytes": return s.bytes > 0
    case "number": return s.numbers > 0
    case "array": return s.arrays > 0
    case "record": return s.records !== undefined
    case "variant": return s.variants.size > 0
  }
}

/** Whether merging an inner record `r` at `position` into `outer` avoids an immediate kind conflict (linear in `r`'s fields). */
const recordCompatible = (outer: Shape, position: Shape, r: HRecord): boolean => {
  const rs = outer.records
  if (!rs) return true
  for (const [key, val] of r.fields) {
    const entry = rs.fields.get(key)
    if (!entry) continue
    const t = resolve(entry.shape)
    if (t === position) {
      if (val.kind !== "record") return false
    } else if (t.occurrences > 0 && !matchesKind(t, val.kind)) {
      return false
    }
  }
  return true
}

export function infer(values: readonly Value[], options: { readonly exclude?: ReadonlySet<Value> } = {}): Inference {
  const exclude = options.exclude
  const shapeOf = new WeakMap<Value, Shape>()
  const root = new Shape()
  // The shapes of the variants and records we are inside, by tag and by key
  // set. A value nested in another one like it (a Comment in a Comment's
  // replies) means the type is recursive: both positions share one shape.
  const openTags = new Map<string, Shape[]>()
  const openRecords = new Map<string, Shape[]>()
  const enclosing = (open: Map<string, Shape[]>, key: string) => open.get(key)?.at(-1)
  const push = (open: Map<string, Shape[]>, key: string, shape: Shape) => {
    let stack = open.get(key)
    if (!stack) open.set(key, (stack = []))
    stack.push(shape)
  }

  const addRecord = (rs: RecordShape, r: HRecord) => {
    rs.count++
    for (const [key, value] of r.fields) {
      if (exclude?.has(value)) continue
      let entry = rs.fields.get(key)
      if (!entry) rs.fields.set(key, (entry = { shape: new Shape(), count: 0 }))
      entry.count++
      add(entry.shape, value)
    }
  }

  const add = (position: Shape, v: Value) => {
    if (exclude?.has(v)) return
    let shape = resolve(position)
    const signature = v.kind === "record" && v.fields.size > 0 ? JSON.stringify([...v.fields.keys()].sort()) : undefined
    const candidate =
      v.kind === "variant" && !NOT_RECURSIVE.has(v.tag) ? enclosing(openTags, v.tag)
      : signature !== undefined ? enclosing(openRecords, signature)
      : undefined
    const outer = candidate !== undefined && (v.kind !== "record" || recordCompatible(resolve(candidate), shape, v)) ? candidate : undefined
    if (outer) shape = union(outer, shape)
    shape.occurrences++
    shapeOf.set(v, shape)
    switch (v.kind) {
      case "string":
        shape.strings++
        return
      case "bytes":
        shape.bytes++
        return
      case "number":
        shape.numbers++
        if (/^-?\d+$/.test(v.text)) shape.integer = true
        else shape.decimal = true
        return
      case "array":
        shape.arrays++
        shape.element ??= new Shape()
        for (const item of v.items) add(shape.element, item)
        return
      case "record":
        if (signature !== undefined) push(openRecords, signature, shape)
        addRecord((shape.records ??= new RecordShape()), v)
        if (signature !== undefined) openRecords.get(signature)!.pop()
        return
      case "variant": {
        let vs = shape.variants.get(v.tag)
        if (!vs) shape.variants.set(v.tag, (vs = new VariantShape()))
        vs.count++
        push(openTags, v.tag, shape)
        const [first] = v.args
        if (isStdTag(v.tag)) {
          vs.validStd &&= v.args.length === 1 && first?.kind === "string" && isValidStd(v.tag, first.value)
        }
        if (v.args.length === 0) vs.bare = true
        // `Some({ … })` wraps a value (a record here), it has no fields of its own.
        else if (v.args.length === 1 && first?.kind === "record" && v.tag !== "Some") {
          shapeOf.set(first, shape)
          addRecord((vs.record ??= new RecordShape()), first)
        } else {
          const variantShape = vs
          vs.arities.add(v.args.length)
          v.args.forEach((arg, i) => add((variantShape.positional[i] ??= new Shape()), arg))
        }
        openTags.get(v.tag)!.pop()
      }
    }
  }

  for (const v of values) add(root, v)
  return { root, documents: values.length, shapeOf }
}

// ── printing in .schema.haus syntax ──────────────────────────

export interface PrintOptions {
  /** Preferred maximum line width before breaking records and variants. */
  readonly width?: number
  /**
   * The shape of the whole file (`Inference.root`) when printing part of it,
   * so recursive types get the same names everywhere (`Comment`, not a name
   * derived from the part being printed).
   */
  readonly context?: Shape
}

/**
 * Print a shape as a schema type, e.g. `{ name: String, type: < Engineer | Designer > }`.
 * Fields missing from some records print as optional fields, `key?: T`.
 * A position holding different kinds (string here, number there) has no
 * schema type but `Any` (a schema has no untagged unions): it prints as `Any`
 * with a comment at the end of its line naming the kinds and suggesting a
 * variant, `Any  // String | Int: use a variant, e.g. < Text String | Num Int >`.
 * A position where no value was seen (`[]`'s elements, `Some` when only
 * `None` was seen) is `Any` too, with a comment saying so. A tag seen with
 * several payload forms (`A` and `A(1)`) is left out of its variant, as no one
 * case takes both and a variant lists a tag once; the variant is open, so it
 * reads that tag as an unknown value, and a comment after its `<` says so.
 * Records and variants holding such a comment print one field or case per
 * line, so the comment sits on the line of its field.
 */
export function printShape(shape: Shape, options: PrintOptions = {}): string {
  const { body, definitions } = printWithDefinitions(shape, options)
  return [body, ...definitions.map(([name, text]) => `type ${name} = ${text}`)].join("\n\n")
}

/** The type of `shape`, plus one definition per recursive type it uses (`type Comment = …`), and any standard modules it references. */
function printWithDefinitions(shape: Shape, options: PrintOptions) {
  const width = options.width ?? 80
  const s = resolve(shape)
  const names = recursiveNames(resolve(options.context ?? s))
  const printer = new ShapePrinter(width, names)
  const body = placeNotes(printer.shape(s, "", 0))
  // Definitions of the recursive types `s` uses, in the order they are reached.
  const used = [...reachable(s)].filter((x) => names.has(x))
  const definitions = used.map((def) => [names.get(def)!, placeNotes(printer.definition(def, ""))] as const)
  return { body, definitions, stdTime: printer.stdTime, usesUuid: printer.usesUuid }
}

/**
 * While printing, the comment for a mixed-kind position travels with its
 * `Any` between these two characters (raw control characters, which keys and
 * tags never print as). `placeNotes` moves each to the end of its line.
 */
const NOTE_OPEN = "\u0001"
const NOTE_CLOSE = "\u0002"
const NOTES = /\u0001([^\u0002]*)\u0002/g

/** Move the notes to the end of their lines as `// …` comments (several on one line joined with `; `). */
const placeNotes = (text: string): string =>
  text.includes(NOTE_OPEN)
    ? text
        .split("\n")
        .map((line) => {
          const notes = [...line.matchAll(NOTES)].map((m) => m[1])
          return notes.length === 0 ? line : `${line.replace(NOTES, "")}  // ${notes.join("; ")}`
        })
        .join("\n")
    : text

/** The number of different kinds seen at a position (strings, numbers, records, each tag, …). */
const kindCount = (s: Shape): number =>
  [s.strings, s.bytes, s.numbers, s.arrays, s.records ? 1 : 0, s.variants.size].filter((n) => n > 0).length

/** The tags a note on a position of several kinds lists; the rest are `…`. */
const MAX_TAGS_SHOWN = 10

/**
 * The kinds seen at a position holding several, and a variant with one case
 * per kind (`String`, `Int` and `< Text String | Num Int >`). Tags seen there
 * are cases already.
 */
const mixedKinds = (s: Shape): { kinds: string[]; variant: string } => {
  const kinds: string[] = []
  const cases: string[] = []
  const add = (kind: string, c: string) => {
    kinds.push(kind)
    cases.push(c)
  }
  if (s.strings) add("String", "Text String")
  if (s.bytes) add("Bytes", "Raw Bytes")
  if (s.numbers) add(s.decimal ? "Decimal" : "Int", s.decimal ? "Num Decimal" : "Num Int")
  if (s.arrays) add("Array …", "List (Array …)")
  if (s.records) add("{ … }", "Rec { … }")
  for (const [tag, v] of [...s.variants].slice(0, MAX_TAGS_SHOWN)) {
    const shown = quoteText(tag)
    const t = v.record || v.positional.length > 0 ? `${shown} …` : shown
    add(t, t)
  }
  if (s.variants.size > MAX_TAGS_SHOWN) add("…", "…")
  return { kinds, variant: `< ${cases.join(" | ")} >` }
}

/** The comment for a position holding several kinds (`String | Int: use a variant, e.g. < Text String | Num Int >`). */
const mixedNote = (s: Shape): string => {
  const { kinds, variant } = mixedKinds(s)
  return `${kinds.join(" | ")}: use a variant, e.g. ${variant}`
}

/** A position where no value was seen (`[]`'s elements, `Some` when only `None` was seen): `Any`, with a note. */
const unseen = (note: string) => `Any${NOTE_OPEN}${note}${NOTE_CLOSE}`
const NO_ELEMENT = "no element seen: replace Any with the element type"
const ONLY_NONE = "only None seen: replace Any with the type in Some"
const NO_VALUE = "no value seen: replace Any with its type"
const TOO_DEEP = "nesting deeper than 128 levels: name an inner type, or use Any"
/** Maximum nesting of `(`, `{`, `<` in a schema type expression (spec §14). */
const MAX_TYPE_NESTING = 128

/** The payload forms a tag (as shown, `quoteText`) was seen with: `A`, `A { … }`, `A(2 values)`. */
const formsOf = (tag: string, v: VariantShape): string[] => [
  ...(v.bare ? [tag] : []),
  ...(v.record ? [`${tag} { … }`] : []),
  ...[...v.arities].sort((a, b) => a - b).map((n) => `${tag}(${n} value${n === 1 ? "" : "s"})`),
]

/** The note for a tag left out of its variant because it was seen with several payload forms. */
const conflictNote = (tag: string, v: VariantShape): string => {
  const shown = quoteText(tag)
  const forms = formsOf(shown, v)
  return `${shown} seen as ${forms.slice(0, -1).join(", ")} and ${forms.at(-1)}, which no one case takes: left out, so this open variant reads it as an unknown value`
}


/** The shapes nested in a shape (fields, elements, payloads), resolved. */
const childrenOf = (s: Shape): [Shape, string | undefined][] => {
  const out: [Shape, string | undefined][] = []
  const fields = (rs: RecordShape | undefined) => {
    if (rs) for (const [k, e] of rs.fields) out.push([resolve(e.shape), k])
  }
  if (s.element) out.push([resolve(s.element), undefined])
  fields(s.records)
  for (const v of s.variants.values()) {
    fields(v.record)
    for (const p of v.positional) out.push([resolve(p), undefined])
  }
  return out
}

/** Every shape reachable from `root` (including itself), in depth-first order. */
const reachable = (root: Shape): Set<Shape> => {
  const seen = new Set<Shape>()
  const stack = [root]
  while (stack.length > 0) {
    const s = stack.pop()!
    if (seen.has(s)) continue
    seen.add(s)
    for (const [child] of childrenOf(s).reverse()) if (!seen.has(child)) stack.push(child)
  }
  return seen
}

/**
 * Find the shapes that contain themselves and name them: after their tag
 * (`Comment`), or `Node` when they have several tags or none.
 * Depth-first with an explicit stack; each shape is visited once.
 */
export function recursiveNames(root: Shape, extraReserved?: Iterable<string>): Map<Shape, string> {
  const state = new Map<Shape, "open" | "done">()
  // The targets of back edges: every cycle contains one, so printing these
  // by name breaks every cycle.
  const recursive = new Set<Shape>()
  const children = (s: Shape) => childrenOf(s).reverse()
  const stack: { shape: Shape; next: [Shape, string | undefined][] }[] = [{ shape: root, next: children(root) }]
  state.set(root, "open")
  while (stack.length > 0) {
    const top = stack[stack.length - 1]!
    const item = top.next.pop()
    if (!item) {
      state.set(top.shape, "done")
      stack.pop()
      continue
    }
    const [child] = item
    const seen = state.get(child)
    if (seen === "open") {
      recursive.add(child)
    } else if (seen === undefined) {
      state.set(child, "open")
      stack.push({ shape: child, next: children(child) })
    }
  }
  const names = new Map<Shape, string>()
  const used = reserved(extraReserved)
  for (const s of recursive) {
    const tags = [...s.variants.keys()]
    const onlyVariants = !s.strings && !s.bytes && !s.numbers && !s.arrays && !s.records
    // A single tag names itself (`Comment`); anything else is a generic `Node`
    // (a field name like `root` or `children` says where it is, not what it is).
    let base = onlyVariants && tags.length === 1 ? tags[0]! : "Node"
    if (used.has(base)) base += "Type"
    let name = base
    for (let i = 2; used.has(name); i++) name = `${base}${i}`
    used.add(name)
    names.set(s, name)
  }
  return names
}

const PRELUDE_BOOL = new Set(["True", "False"])
const PRELUDE_MAYBE = new Set(["None", "Some"])

/**
 * Whether the variants at a position are a `Maybe`: only `None` without a
 * payload and `Some` with exactly one argument. `Some(1, 2)` or `None(3)` is
 * an ordinary variant that happens to use these tags.
 */
export const isMaybeShape = (shape: Shape): boolean =>
  [...shape.variants].every(([tag, v]) =>
    PRELUDE_MAYBE.has(tag) && !v.record && (tag === "None" ? v.positional.length === 0 : !v.bare && v.positional.length === 1))

/** Prelude and standard-module type names a recursive type must not take (spec §13, §14). */
const PRELUDE_NAMES = [
  "String", "Bytes", "Int", "Int8", "Int16", "Int32", "Int64",
  "UInt8", "UInt16", "UInt32", "UInt64", "Float32", "Float64", "Decimal",
  "Bool", "Maybe", "Result", "Array", "Map", "Any", "Secret", "Stream",
  ...STD_TIME_TYPES, "Uuid", "Root", "Item",
] as const

const reserved = (extra?: Iterable<string>) => new Set<string>([...PRELUDE_NAMES, ...(extra ?? [])])

/** A shape that only ever held strings. */
const onlyStrings = (shape: Shape | undefined) => {
  const s = shape && resolve(shape)
  return s !== undefined && s.strings === s.occurrences && s.occurrences > 0
}

/**
 * Prints shapes, breaking records and variants over several lines when they
 * don't fit. Each shape's one-line form is computed once and given up as soon
 * as it gets wider than the line, and the multi-line form is built once per
 * shape, so printing is linear in the size of the shape. (Trying the one-line
 * form at every level and re-rendering on failure would be exponential in the
 * nesting depth: a small hostile file could hang the editor.)
 *
 * `ind` is the indentation for the multi-line form; `null` asks for the
 * one-line form, or `null` back if there is none within the width.
 */
class ShapePrinter {
  private readonly flatCache = new Map<object, string | null>()
  readonly stdTime = new Set<StdTimeType>()
  usesUuid = false

  constructor(
    private readonly width: number,
    /** Recursive shapes, printed by name; their definitions are printed separately. */
    private readonly names: ReadonlyMap<Shape, string> = new Map(),
  ) {}

  /** Whether printing `shape` inside `Array …`, `Maybe …`, or a positional arg wraps it in `( … )`, adding one nesting level. */
  private wrapsInParens(shape: Shape): boolean {
    const s = resolve(shape)
    if (this.names.has(s) || kindCount(s) > 1 || s.occurrences === 0) return false
    if (s.arrays > 0) return true
    if (s.variants.size > 0 && isMaybeShape(s)) return true
    return false
  }

  /** Whether `flatCache` is safe at `depth`: a flat string of length `<= width` can nest at most `width / 2` levels. */
  private canCacheFlat(depth: number): boolean {
    return depth + Math.ceil(this.width / 2) <= MAX_TYPE_NESTING
  }

  /** The body of a recursive type's definition (where `shape` itself would print its name). */
  definition(shape: Shape, ind: string): string {
    const flat = this.parts(shape, null, 0)
    if (flat !== null && ind.length + flat.length <= this.width) return flat
    return this.parts(shape, ind, 0)!
  }

  private flat(key: object, depth: number, build: () => string | null): string | null {
    if (!this.canCacheFlat(depth)) {
      const out = build()
      return out !== null && (out.length > this.width || out.includes(NOTE_OPEN)) ? null : out
    }
    let out = this.flatCache.get(key)
    if (out === undefined) {
      out = build()
      // A note must end up on the line of its field or case: no one-line form then.
      if (out !== null && (out.length > this.width || out.includes(NOTE_OPEN))) out = null
      this.flatCache.set(key, out)
    }
    return out
  }

  shape(s: Shape, ind: string, depth?: number): string
  shape(s: Shape, ind: string | null, depth?: number): string | null
  shape(shape: Shape, ind: string | null, depth = 0): string | null {
    const s = resolve(shape)
    const name = this.names.get(s)
    if (name !== undefined) return name
    if (ind === null) return this.flat(s, depth, () => this.parts(s, null, depth))
    return this.parts(s, ind, depth)!
  }

  private parts(s: Shape, ind: string | null, depth: number): string | null {
    // Several kinds here: a schema has no untagged unions, so `Any`, with a note.
    if (kindCount(s) > 1) return `Any${NOTE_OPEN}${mixedNote(s)}${NOTE_CLOSE}`
    const parts: string[] = []
    if (s.strings) parts.push("String")
    if (s.bytes) parts.push("Bytes")
    if (s.numbers) parts.push(s.decimal ? "Decimal" : "Int")
    if (s.arrays) {
      const elem = s.element && resolve(s.element)
      let element: string | null
      if (!elem || elem.occurrences === 0) {
        element = unseen(NO_ELEMENT)
      } else if (this.wrapsInParens(elem)) {
        element = depth >= MAX_TYPE_NESTING ? unseen(TOO_DEEP) : this.shape(elem, ind, depth + 1)
      } else {
        element = this.shape(elem, ind, depth)
      }
      if (element === null) return null
      parts.push(`Array ${paren(element)}`)
    }
    if (s.records) {
      if (depth >= MAX_TYPE_NESTING) return unseen(TOO_DEEP)
      const r = this.record(s.records, ind, 0, depth + 1)
      if (r === null) return null
      parts.push(r)
    }
    if (s.variants.size) {
      const v = this.variants(s, ind, depth)
      if (v === null) return null
      parts.push(v)
    }
    return parts[0] ?? unseen(NO_VALUE)
  }

  /** `used`: columns already taken on the first line (e.g. by a tag before the `{`). */
  private record(rs: RecordShape, ind: string | null, used: number, depth: number): string | null {
    if (rs.fields.size === 0) return "{}"
    const field = (key: string, entry: { shape: Shape; count: number }, at: string | null) => {
      const type = this.shape(entry.shape, at, depth)
      if (type === null) return null
      // Missing from some records: an optional field (`key?: T`), never a Maybe.
      const optional = entry.count < rs.count ? "?" : ""
      return `${BARE_KEY.test(key) ? key : escaped(key)}${optional}: ${type}`
    }
    const flat = this.flat(rs, depth, () => {
      const fields: string[] = []
      let length = 0
      for (const [k, e] of rs.fields) {
        const f = field(k, e, null)
        if (f === null || (length += f.length + 2) > this.width) return null
        fields.push(f)
      }
      return `{ ${fields.join(", ")} }`
    })
    if (ind === null || (flat !== null && ind.length + used + flat.length <= this.width)) return flat
    const inner = ind + "  "
    return `{\n${[...rs.fields].map(([k, e]) => `${inner}${field(k, e, inner)},\n`).join("")}${ind}}`
  }

  private variants(s: Shape, ind: string | null, depth: number): string | null {
    const variants = s.variants
    const tags = [...variants.keys()]
    const allBare = [...variants.values()].every((v) => v.bare && !v.record && v.positional.length === 0)
    if (allBare && tags.every((t) => PRELUDE_BOOL.has(t))) return "Bool"
    if (isMaybeShape(s)) {
      const some = variants.get("Some")?.positional[0]
      if (!some) return `Maybe ${unseen(ONLY_NONE)}`
      const inner = this.wrapsInParens(some)
        ? depth >= MAX_TYPE_NESTING ? unseen(TOO_DEEP) : this.shape(some, ind, depth + 1)
        : this.shape(some, ind, depth)
      return inner === null ? null : `Maybe ${paren(inner)}`
    }
    if (tags.length === 1) {
      const [tag] = tags as [string]
      const v = variants.get(tag)!
      const positionalOnly = !v.bare && !v.record
      if (positionalOnly && isStdTag(tag) && v.positional.length === 1 && onlyStrings(v.positional[0]) && v.validStd) {
        if (tag === "Uuid") this.usesUuid = true
        else this.stdTime.add(tag as StdTimeType)
        return tag
      }
    }
    if (depth >= MAX_TYPE_NESTING) return unseen(TOO_DEEP)
    const innerDepth = depth + 1
    const renderCase = (tag: string, v: VariantShape, at: string | null): string | null => {
      const payloads: string[] = []
      if (v.record) {
        if (innerDepth >= MAX_TYPE_NESTING) {
          payloads.push(`${tag} ${unseen(TOO_DEEP)}`)
        } else {
          // The record follows the tag on the same line: leave room for "| Tag ".
          const r = this.record(v.record, at, tag.length + 3, innerDepth + 1)
          if (r === null) return null
          payloads.push(`${tag} ${r}`)
        }
      }
      if (v.positional.length) {
        const args: string[] = []
        for (const p of v.positional) {
          const a = this.wrapsInParens(p)
            ? innerDepth >= MAX_TYPE_NESTING ? unseen(TOO_DEEP) : this.shape(p, at, innerDepth + 1)
            : this.shape(p, at, innerDepth)
          if (a === null) return null
          args.push(paren(a))
        }
        payloads.push(`${tag} ${args.join(" ")}`)
      }
      if (v.bare || payloads.length === 0) payloads.unshift(tag)
      return payloads.join(" | ")
    }
    // A tag seen with different payloads (`A` and `A(1)`): one case takes one
    // form only, and a variant can't list a tag twice. The tag is left out:
    // the variant is open, so it reads that tag as an unknown value.
    const kept = [...variants].filter(([, v]) => formsOf("", v).length <= 1)
    const left = [...variants].filter(([, v]) => formsOf("", v).length > 1)
    const note = left.length === 0 ? "" : left.map(([t, v]) => `${NOTE_OPEN}${conflictNote(t, v)}${NOTE_CLOSE}`).join("")
    const flat = this.flat(variants, depth, () => {
      if (note) return null
      const cases: string[] = []
      let length = 0
      for (const [t, v] of kept) {
        const c = renderCase(t, v, null)
        if (c === null || (length += c.length + 3) > this.width) return null
        cases.push(c)
      }
      return `< ${cases.join(" | ")} >`
    })
    if (ind === null || (flat !== null && ind.length + flat.length <= this.width)) return flat
    if (kept.length === 0) return `<${note} >`
    // One case per line:
    //   <
    //     | Engineer {
    //         level: Senior,
    //       }
    //     | Designer { tools: Array String }
    //   >
    const at = ind + "    "
    return `<${note}\n${kept.map(([t, v]) => `${ind}  | ${renderCase(t, v, at)}`).join("\n")}\n${ind}>`
  }
}

/** Parenthesize a type that has spaces, unless it's already bracketed. */
const paren = (t: string) => {
  const first = t[0]
  const last = t[t.length - 1]
  if ((first === "<" && last === ">") || (first === "{" && last === "}")) return t
  // `Any` with its note is one word.
  return /^\w+$/.test(t.replace(NOTES, "")) ? t : `(${t})`
}

// ── what keeps the data from having a schema ─────────────────

/**
 * A position whose type can't be inferred from the data: it holds several
 * kinds (a schema has no untagged unions), a tag in several payload forms
 * (a variant lists a tag once, with one form), or nothing to infer from (an
 * array never seen with an element, a `Maybe` only seen as `None`).
 */
export interface InferenceProblem {
  readonly kind: "mixed-kinds" | "tag-forms" | "no-element" | "only-none" | "no-value" | "too-deep" | "too-large"
  /**
   * Where, in the error path syntax (spec §15) with `[*]` for any element: `$.rows[*]`. Shown to a person, so
   * each key is cut at 40 characters, marked with `…` (spec §14, schema.check.shown-paths).
   */
  readonly path: string
  /** What was seen there and how to fix it. */
  readonly message: string
}

/** At most this many problems are given (`inferenceProblems`, `HausInferenceError`); the others are counted. */
export const MAX_INFERENCE_PROBLEMS = 100

/** The data has no schema as it is: the positions where inference had to stop, at most MAX_INFERENCE_PROBLEMS, and how many more. */
export class HausInferenceError extends Error {
  override readonly name = "HausInferenceError"
  constructor(
    readonly problems: readonly InferenceProblem[],
    /** The problems past MAX_INFERENCE_PROBLEMS, not given. */
    readonly more: number = 0,
  ) {
    super(`no schema fits this data as it is:\n${problems.map((p) => `  ${p.path}: ${p.message}`).join("\n")}${more > 0 ? `\n  …and ${more} more not shown` : ""}`)
  }
}

/** Any element of an array or a stream (`[*]`), as a step of a path. */
const ANY: unique symbol = Symbol("any element")
/** A path, kept as its last step and the path before it (made only into text for a problem given). */
interface At { readonly up: At | undefined; readonly step: string | number | typeof ANY }

const pathText = (at: At | undefined): string => {
  const steps: (string | number | typeof ANY)[] = []
  for (let a = at; a !== undefined; a = a.up) steps.push(a.step)
  return "$" + steps.reverse().map((s) => (s === ANY ? "[*]" : formatShownPath([s]).slice(1))).join("")
}

/**
 * The positions of an inference that have no schema type, each once, at the
 * first path that reaches it (breadth first, so the shortest), and how many
 * there are past MAX_INFERENCE_PROBLEMS. Recursive shapes are visited once.
 */
const problemsOf = (inference: Inference): { readonly problems: InferenceProblem[]; readonly more: number } => {
  const problems: InferenceProblem[] = []
  let more = 0
  const problem = (kind: InferenceProblem["kind"], at: At | undefined, message: () => string): void => {
    if (problems.length >= MAX_INFERENCE_PROBLEMS) more++
    else problems.push({ kind, path: pathText(at), message: message() })
  }
  const root = resolve(inference.root)
  const names = recursiveNames(root)
  const wraps = (shape: Shape): boolean => {
    const s = resolve(shape)
    if (names.has(s) || kindCount(s) > 1 || s.occurrences === 0) return false
    return s.arrays > 0 || (s.variants.size > 0 && isMaybeShape(s))
  }
  const seen = new Set<Shape>()
  const step = (up: At | undefined, s: At["step"]): At => ({ up, step: s })
  const queue: [Shape, At | undefined, number][] = [[root, inference.documents > 1 ? step(undefined, ANY) : undefined, 0]]
  const visit = (shape: Shape, at: At, depth: number) => {
    const s = resolve(shape)
    if (!seen.has(s)) queue.push([s, at, names.has(s) ? 0 : depth])
  }
  const fields = (rs: RecordShape | undefined, at: At | undefined, depth: number) => {
    if (rs) for (const [key, e] of rs.fields) visit(e.shape, step(at, key), depth)
  }
  for (let i = 0; i < queue.length; i++) {
    const [s, at, depth] = queue[i]!
    if (seen.has(s)) continue
    seen.add(s)
    if (kindCount(s) > 1) {
      problem("mixed-kinds", at, () => {
        const { kinds, variant } = mixedKinds(s)
        return `${kinds.slice(0, -1).join(", ")} and ${kinds.at(-1)} seen here; a schema has no untagged unions: use a variant, e.g. ${variant}`
      })
      continue
    }
    if (s.occurrences === 0) {
      problem("no-value", at, () => "no value seen: add data, or write the type")
      continue
    }
    if (s.arrays) {
      const element = s.element && resolve(s.element)
      if (element && element.occurrences > 0) {
        if (wraps(element) && depth >= MAX_TYPE_NESTING) {
          problem("too-deep", step(at, ANY), () => "types nested deeper than 128 levels: name an inner type, or use Any")
        } else {
          visit(element, step(at, ANY), wraps(element) ? depth + 1 : depth)
        }
      } else {
        problem("no-element", step(at, ANY), () => "no element seen: add data where this array has one, or write the element type")
      }
    }
    if (s.records) {
      if (depth >= MAX_TYPE_NESTING) {
        problem("too-deep", at, () => "types nested deeper than 128 levels: name an inner type, or use Any")
      } else {
        fields(s.records, at, depth + 1)
      }
    }
    if (s.variants.size === 0) continue
    if (isMaybeShape(s)) {
      const some = s.variants.get("Some")?.positional[0]
      if (some) {
        if (wraps(some) && depth >= MAX_TYPE_NESTING) {
          problem("too-deep", step(at, 0), () => "types nested deeper than 128 levels: name an inner type, or use Any")
        } else {
          visit(some, step(at, 0), wraps(some) ? depth + 1 : depth)
        }
      } else {
        problem("only-none", at, () => "only None seen: add data with Some(…) here, or write the type")
      }
      continue
    }
    const tags = [...s.variants.keys()]
    if (tags.length === 1) {
      const [tag] = tags as [string]
      const v = s.variants.get(tag)!
      if (!v.bare && !v.record && isStdTag(tag) && v.positional.length === 1 && onlyStrings(v.positional[0]) && v.validStd) {
        continue
      }
    }
    if (depth >= MAX_TYPE_NESTING) {
      problem("too-deep", at, () => "types nested deeper than 128 levels: name an inner type, or use Any")
      continue
    }
    const innerDepth = depth + 1
    for (const [tag, v] of s.variants) {
      const shown = quoteText(tag)
      const forms = formsOf(shown, v)
      if (forms.length > 1) {
        problem("tag-forms", at, () => `${shown} seen as ${forms.slice(0, -1).join(", ")} and ${forms.at(-1)}; a variant lists a tag once, with one payload: use one form, or a tag for each`)
        continue
      }
      if (v.record) {
        if (innerDepth >= MAX_TYPE_NESTING) {
          problem("too-deep", at, () => "types nested deeper than 128 levels: name an inner type, or use Any")
        } else {
          fields(v.record, at, innerDepth + 1)
        }
      }
      v.positional.forEach((p, idx) => {
        if (wraps(p) && innerDepth >= MAX_TYPE_NESTING) {
          problem("too-deep", step(at, idx), () => "types nested deeper than 128 levels: name an inner type, or use Any")
        } else {
          visit(p, step(at, idx), wraps(p) ? innerDepth + 1 : innerDepth)
        }
      })
    }
  }
  return { problems, more }
}

/**
 * The positions of an inference that have no schema type, each once, at the
 * first path that reaches it (breadth first, so the shortest): at most
 * MAX_INFERENCE_PROBLEMS of them. Recursive shapes are visited once.
 */
export function inferenceProblems(inference: Inference): InferenceProblem[] {
  return problemsOf(inference).problems
}

export interface InferOptions extends PrintOptions {
  /**
   * Infer a schema even where the data has none: a position holding several
   * kinds, or where nothing was seen, becomes `Any`, and a tag seen in several
   * forms is left out of its (open) variant, each with a comment saying why.
   */
  readonly allowAny?: boolean
}

/**
 * A `.schema.haus` document describing the given values, or the positions
 * where no schema type fits them (`HausInferenceError`): several kinds at one
 * place, a tag in several forms, an empty array or a `Maybe` only seen as
 * `None`. With `allowAny`, those become `Any`, with a comment.
 */
export function inferSchema(values: readonly Value[], options: InferOptions = {}): Result<string, HausInferenceError> {
  const inference = infer(values)
  if (!options.allowAny) {
    const { problems, more } = problemsOf(inference)
    if (problems.length > 0) return Result.fail(new HausInferenceError(problems, more))
  }
  const text = printSchema(inference, options)
  if (overBytes(text, MAX_SCHEMA_BYTES)) {
    if (!options.allowAny) {
      return Result.fail(new HausInferenceError([{ kind: "too-large", path: "$", message: "the inferred schema is larger than 1 MiB: split it into smaller types or use a Map" }]))
    }
    return Result.succeed(tooLargeSchema(inference.documents))
  }
  return Result.succeed(text)
}

const schemaHeader = (documents: number): string =>
  `// Inferred from ${documents} value${documents === 1 ? "" : "s"}. Review before use:\n// optional fields, Int vs Decimal and open vs closed variants are guesses.\n\n`

const tooLargeSchema = (documents: number): string => {
  const note = "Any  // inferred schema is larger than 1 MiB: split it into smaller types or use a Map"
  return documents !== 1
    ? `${schemaHeader(documents)}type Item =\n  ${note}\n\ntype Root = Stream Item\n`
    : `${schemaHeader(documents)}type Root =\n  ${note}\n`
}

const printSchema = ({ root, documents }: Inference, options: PrintOptions): string => {
  const { body, definitions, stdTime, usesUuid } = printWithDefinitions(root, options)
  const imports: string[] = []
  const times = STD_TIME_TYPES.filter((t) => stdTime.has(t))
  if (times.length > 0) imports.push(`import std/time (${times.join(", ")})`)
  if (usesUuid) imports.push("import std/uuid (Uuid)")
  const header = schemaHeader(documents) + (imports.length > 0 ? `${imports.join("\n")}\n\n` : "")
  const type = (name: string, text: string) => `type ${name} =\n  ${text.replaceAll("\n", "\n  ")}\n`
  const defs = definitions.map(([name, text]) => "\n" + type(name, text)).join("")
  return documents !== 1
    ? `${header}${type("Item", body)}${defs}\ntype Root = Stream Item\n`
    : `${header}${type("Root", body)}${defs}`
}
