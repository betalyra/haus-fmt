/**
 * The plain JS view of haus data, with the type inferred from the data
 * itself (no schema): `parsePlain` converts the values, `plainDeclarations`
 * prints their TypeScript type. Both follow the same rules, so the values
 * always have the type that was printed. `.haus` imports without a schema
 * (@haus-fmt/import) and `parseWith` (standard.ts) use this view.
 *
 *   String            → string            Bytes          → Uint8Array
 *   whole numbers     → bigint (any size) decimals       → string (exact: "19.90")
 *   True / False      → boolean           None / Some(x) → { _tag: "None" } | { _tag: "Some"; value: T }
 *   bare tags only    → "A" | "B"         Date("…") etc. → string
 *   other variants    → { _tag: "Circle"; radius: string } | { _tag: "Point"; values: [bigint, bigint] }
 *   fields missing from some records → key?: T
 *   types nested in themselves       → named type aliases (type Comment = …)
 */
import { defineOwn } from "./own.js"
import { decodeTooDeep, guardStack, START } from "./errors.js"
import { checkText, Parser, withDefaults, type Limits } from "./parser.js"
import { inferShapes, isMaybeShape, printShape, recursiveNames, resolve, type RecordShape, type Shape, type VariantShape } from "./infer.js"
import { isContainer, type Value } from "./value.js"

const parseAll = (text: string, limits: Partial<Limits> = {}): Value[] => {
  const l = withDefaults(limits)
  checkText(text, l)
  return new Parser(text, START, l).parseSequence()
}
const INTEGER = /^-?\d+$/

const TIME_TAGS = new Set(["Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"])
const BOOL = new Set(["True", "False"])

type VariantMode =
  | { readonly kind: "bool" }
  | { readonly kind: "maybe"; readonly some: Shape | undefined }
  | { readonly kind: "string-tag" }
  | { readonly kind: "enum" }
  | { readonly kind: "tagged" }

const isBare = (v: VariantShape) => v.bare && !v.record && v.positional.length === 0
const onlyKind = (s: Shape | undefined, kind: "strings" | "numbers") => {
  const r = s && resolve(s)
  return r !== undefined && r[kind] === r.occurrences && r.occurrences > 0
}

/** How the variants seen at one position are represented in TypeScript. Looks at every tag seen there: once per position, not per value. */
function variantMode(shape: Shape): VariantMode {
  const tags = [...shape.variants.keys()]
  const cases = [...shape.variants.values()]
  if (tags.every((t) => BOOL.has(t)) && cases.every(isBare)) return { kind: "bool" }
  // A Maybe is tagged like the schema's `h.Maybe`, so `Some(None)` stays apart from `None`.
  if (isMaybeShape(shape)) return { kind: "maybe", some: shape.variants.get("Some")?.positional[0] }
  if (tags.length === 1) {
    const [tag] = tags as [string]
    const v = shape.variants.get(tag)!
    const positionalOnly = !v.bare && !v.record
    if (positionalOnly && TIME_TAGS.has(tag) && v.positional.length === 1 && onlyKind(v.positional[0], "strings")) return { kind: "string-tag" }
  }
  if (cases.every(isBare)) return { kind: "enum" }
  return { kind: "tagged" }
}

// ── types ────────────────────────────────────────────────────

const KEY = /^[A-Za-z_$][A-Za-z0-9_$]*$/
const TS_ESCAPE = /[\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069]/g
const prop = (k: string) =>
  KEY.test(k) ? k : JSON.stringify(k).replace(TS_ESCAPE, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, "0")}`)

class TypePrinter {
  private readonly names: ReadonlyMap<Shape, string>

  constructor(names: ReadonlyMap<Shape, string>) {
    this.names = names
  }

  type(shape: Shape, top = false): string {
    const s = resolve(shape)
    const name = this.names.get(s)
    if (name !== undefined && !top) return name
    const parts: string[] = []
    if (s.strings) parts.push("string")
    if (s.bytes) parts.push("Uint8Array")
    if (s.integer) parts.push("bigint")
    if (s.decimal) parts.push("string")
    if (s.arrays) parts.push(`ReadonlyArray<${s.element ? this.type(s.element) : "never"}>`)
    if (s.records) parts.push(this.record(s.records))
    if (s.variants.size) parts.push(this.variants(s))
    return parts.length === 0 ? "unknown" : [...new Set(parts)].join(" | ")
  }

  private fields(rs: RecordShape): string[] {
    return [...rs.fields].map(([k, e]) => `readonly ${prop(k)}${e.count < rs.count ? "?" : ""}: ${this.type(e.shape)}`)
  }

  private record(rs: RecordShape): string {
    const fields = this.fields(rs)
    return fields.length === 0 ? "{}" : `{ ${fields.join("; ")} }`
  }

  private variants(s: Shape): string {
    const mode = variantMode(s)
    switch (mode.kind) {
      case "bool": return "boolean"
      case "maybe": return [
        ...(s.variants.has("None") ? [`{ readonly _tag: "None" }`] : []),
        ...(mode.some ? [`{ readonly _tag: "Some"; readonly value: ${this.type(mode.some)} }`] : []),
      ].join(" | ")
      case "string-tag": return "string"
      case "enum": return [...s.variants.keys()].map((t) => JSON.stringify(t)).join(" | ")
      case "tagged": {
        const cases: string[] = []
        for (const [tag, v] of s.variants) {
          const t = `readonly _tag: ${JSON.stringify(tag)}`
          if (v.bare) cases.push(`{ ${t} }`)
          // A payload with a field `_tag` is nested, so the field can't replace the tag.
          if (v.record) cases.push(v.record.fields.has("_tag") ? `{ ${t}; readonly value: { ${this.fields(v.record).join("; ")} } }` : `{ ${[t, ...this.fields(v.record)].join("; ")} }`)
          if (v.arities.size > 0) {
            for (const n of [...v.arities].sort((a, b) => a - b)) {
              cases.push(`{ ${t}; readonly values: readonly [${v.positional.slice(0, n).map((p) => this.type(p)).join(", ")}] }`)
            }
          }
        }
        return cases.join(" | ")
      }
    }
  }
}

/** A TypeScript module declaring the file's default export, in the plain view. */
export function plainDeclarations(text: string, fileName = "value.haus"): string {
  const values = parseAll(text)
  const { root } = inferShapes(values)
  const names = recursiveNames(resolve(root), ["ReadonlyArray", "Uint8Array"])
  const printer = new TypePrinter(names)
  const doc = (body: string) => `/**\n * ${body.replaceAll("*/", "*\\/").split("\n").join("\n * ")}\n */\n`
  const schema = (s: Shape) => "```haus-schema\n" + printShape(s, { context: root }) + "\n```"
  const aliases = [...names]
    .map(([shape, name]) => `${doc(`Inferred from the data:\n\n${schema(shape)}`)}type ${name} = ${printer.type(shape, true)};\n`)
    .join("")
  const item = printer.type(root)
  const stream = values.length !== 1
  const type = stream ? `ReadonlyArray<${values.length === 0 ? "never" : item}>` : item
  const what = stream ? `${values.length} values, each` : "1 value"
  const name = identifier(fileName)
  return `${aliases}${doc(`${basename(fileName)}: ${what} of this type, inferred from the data:\n\n${schema(root)}`)}` +
    `declare const ${name}: ${type};\nexport default ${name};\n`
}

const basename = (path: string) => path.split(/[\\/]/).pop() ?? path

/** `user-update.haus` → `userUpdate`, a name for hovers. */
function identifier(fileName: string): string {
  const stem = basename(fileName).replace(/\.haus$/, "")
  const camel = stem.replace(/[^A-Za-z0-9]+(.)?/g, (_, c: string | undefined) => (c ? c.toUpperCase() : ""))
  const name = /^[A-Za-z_$]/.test(camel) ? camel : `_${camel}`
  return RESERVED.has(name) || name === "" ? `${name}Value` : name
}

const RESERVED = new Set(["default", "class", "function", "var", "let", "const", "new", "delete", "enum", "export", "import", "in", "this", "void", "with", "yield", "await"])

// ── values ───────────────────────────────────────────────────

/** The `variantMode` of each position of one conversion, computed when first needed. */
type Modes = (shape: Shape) => VariantMode

const variantModes = (): Modes => {
  const known = new Map<Shape, VariantMode>()
  return (shape) => {
    const seen = known.get(shape)
    if (seen !== undefined) return seen
    const mode = variantMode(shape)
    known.set(shape, mode)
    return mode
  }
}

function plain(v: Value, shape: Shape, modes: Modes): unknown {
  const s = resolve(shape)
  switch (v.kind) {
    case "string": return v.value
    case "bytes": return v.bytes
    // Each number by itself: a whole number is a bigint, a decimal its exact text. A value's
    // type never depends on the other values (a stream reader can't look ahead).
    case "number": return INTEGER.test(v.text) ? BigInt(v.text) : v.text
    case "array": return v.items.map((x) => plain(x, s.element!, modes))
    case "record": return fields(v, s.records!, modes)
    case "variant": {
      const mode = modes(s)
      const vs = s.variants.get(v.tag)!
      switch (mode.kind) {
        case "bool": return v.tag === "True"
        case "maybe": return v.tag === "None" ? { _tag: "None" } : { _tag: "Some", value: plain(v.args[0]!, vs.positional[0]!, modes) }
        case "string-tag": return (v.args[0] as Extract<Value, { kind: "string" }>).value
        case "enum": return v.tag
        case "tagged": {
          const [first] = v.args
          if (v.args.length === 0) return { _tag: v.tag }
          if (v.args.length === 1 && first!.kind === "record" && v.tag !== "Some") {
            // A payload with a field `_tag` (in any occurrence) is nested, so it can't replace the tag.
            const payload = fields(first!, vs.record!, modes)
            return vs.record!.fields.has("_tag") ? { _tag: v.tag, value: payload } : { _tag: v.tag, ...payload }
          }
          return { _tag: v.tag, values: v.args.map((a, i) => plain(a, vs.positional[i]!, modes)) }
        }
      }
    }
  }
}

function fields(r: Extract<Value, { kind: "record" }>, rs: RecordShape, modes: Modes): Record<string, unknown> {
  const out: Record<string, unknown> = {}
  for (const [k, x] of r.fields) {
    // Defined: a "__proto__" key is data, not the object's prototype.
    defineOwn(out, k, plain(x, rs.fields.get(k)!.shape, modes))
  }
  return out
}

/** Values in the plain view, typed by what all of them have in common. */
export function toPlain(values: readonly Value[]): unknown[] {
  // The engine's stack overflow is `nesting-too-deep` at `$` (spec §7).
  return guardStack(() => {
    const { root } = inferShapes(values)
    const modes = variantModes()
    return values.map((v) => plain(v, root, modes))
  }, decodeTooDeep(), () => values.some(isContainer))
}

/** A file's values in the plain view: its one value, or an array for a stream. */
export function parsePlain(text: string, limits: Partial<Limits> = {}): unknown {
  const values = parseAll(text, limits)
  const out = toPlain(values)
  return values.length === 1 ? out[0] : out
}
