/**
 * T5: one-pass, schema-directed decoding, text → the objects `h.parse`
 * returns, by a decoder generated per schema (JavaScript source, run with
 * `new Function`), driven by the copied Reader (reader.ts) and its switches.
 *
 * The package already has this (codec.ts: closures, `h.parse`'s default;
 * codegen.ts: generated code for schemas marked by `h.optimize`). This is a
 * copy of codegen.ts's read side with what it leaves to closures written in
 * place: every leaf (String, Int, Float64, Bool, enums, std/time tags, …) is
 * read inline where its value goes (array items, record fields, Maybe), so
 * no call is made per leaf. And T4/T8 (`fastNumbers`): Float64 and Int
 * values made straight from the digits (`Reader.fastFloat`, `fastInt`), no
 * text in between, where that is exact.
 *
 * The contract is codec.ts's: on anything at all wrong, the result is
 * dropped and the package's generic path (`h.parse` with `withCodec(…,
 * "generic")`) runs and reports the error, so errors are the package's. The
 * step budget is counted as codegen counts it.
 *
 * Shapes not generated here (Secret, refinements, transforms, Recursive,
 * BigInt ranges, schemas written by hand): the schema is not compiled and
 * `parseTyped` uses the package's `h.parse`. None occurs in the three corpora.
 */
import { fail, HOLE, unknownOf } from "../../../typescript/packages/haus/dist/codec.js"
import { withCodec } from "../../../typescript/packages/haus/dist/codegen.js"
import { checkWellFormed, START } from "../../../typescript/packages/haus/dist/errors.js"
import { specialFloat, toFloat } from "../../../typescript/packages/haus/dist/float.js"
import { h } from "../../../typescript/packages/haus/dist/index.js"
import { INTEGER } from "../../../typescript/packages/haus/dist/number.js"
import { decodeContext, decodeSteps, shapeOf } from "../../../typescript/packages/haus/dist/schema.js"
import { uncheckedVariant } from "../../../typescript/packages/haus/dist/value.js"
import { anyReader } from "./generic.ts"
import { ARGS, ARRAY, BYTES, CLOSE_ARGS, CLOSE_ARRAY, NO_PAYLOAD, NUMBER, PAYLOAD_RECORD, Reader, RECORD, STRING, VARIANT, type Flags } from "./reader.ts"

type AnySchema = object
type Read = (r: Reader, cx: unknown, depth: number) => unknown

export interface TypedConfig {
  readonly flags: Flags
  /** T4/T8: Float64 and Int from the digits, without the text. */
  readonly fastNumbers: boolean
}

const STEP = "if (++cx.steps > cx.maxSteps) fail()"
const BARE_KEY = /^[a-z_][A-Za-z0-9_]*$/
const IDENTIFIER = /^[A-Za-z_$][A-Za-z0-9_$]*$/
const literalKey = (key: string) => (key === "__proto__" ? `["__proto__"]` : JSON.stringify(key))
const member = (key: string) => (IDENTIFIER.test(key) ? `.${key}` : `[${JSON.stringify(key)}]`)

class NotSupported extends Error {}

const runtime = () => ({
  fail, HOLE, unknownOf, INTEGER, toFloat, specialFloat, uncheckedVariant, readAny: anyReader(),
  define: (o: object, k: string, v: unknown) => Object.defineProperty(o, k, { value: v, writable: true, enumerable: true, configurable: true }),
})
const PRELUDE = `"use strict"\nconst { fail, HOLE, unknownOf, INTEGER, toFloat, specialFloat, uncheckedVariant, readAny, define } = rt\n`

class Generator {
  readonly env: unknown[] = []
  private readonly envNames = new Map<unknown, string>()
  private readonly functions: string[] = []
  private readonly readers = new Map<AnySchema, string>()
  private readonly fieldReaders = new Map<AnySchema, string>()
  private count = 0
  private readonly fast: boolean
  constructor(fast: boolean) {
    this.fast = fast
  }

  source(root: string): string {
    const env = this.env.map((_, i) => `const e${i} = env[${i}]\n`).join("")
    return `${PRELUDE}${env}${this.functions.join("")}return ${root}\n`
  }

  private ref(x: unknown): string {
    const known = this.envNames.get(x)
    if (known !== undefined) return known
    const name = `e${this.env.length}`
    this.env.push(x)
    this.envNames.set(x, name)
    return name
  }

  /**
   * Statements that read `s`'s value into `x` (a declared variable), the value
   * at `depth`: a leaf in place, anything else by a call to its function.
   * Leaves count their step as codec.ts's closures do. `t` is a scratch variable.
   */
  readInto(s: AnySchema, x: string, depth: string): string {
    const shape = shapeOf(s as never) as { kind: string } & Record<string, unknown> | undefined
    if (shape === undefined) throw new NotSupported("a schema written by hand")
    switch (shape.kind) {
      case "string":
        return `${STEP}; if (r.next() !== ${STRING}) fail(); ${x} = r.string()`
      case "int":
        return this.fast
          ? `${STEP}; if (r.next() !== ${NUMBER}) fail(); t = r.fastInt(); if (t !== undefined) ${x} = BigInt(t); else { t = r.number(); if (!INTEGER.test(t)) fail(); ${x} = BigInt(t) }`
          : `${STEP}; if (r.next() !== ${NUMBER}) fail(); t = r.number(); if (!INTEGER.test(t)) fail(); ${x} = BigInt(t)`
      case "smallInt": {
        const range = `if (!(${x} >= ${num(shape.min as number)} && ${x} <= ${num(shape.max as number)})) fail()`
        return this.fast
          ? `${STEP}; if (r.next() !== ${NUMBER}) fail(); t = r.fastInt(); if (t !== undefined) ${x} = t + 0; else { t = r.number(); if (!INTEGER.test(t)) fail(); ${x} = Number(t) + 0 }; ${range}`
          : `${STEP}; if (r.next() !== ${NUMBER}) fail(); t = r.number(); if (!INTEGER.test(t)) fail(); ${x} = Number(t) + 0; ${range}`
      }
      case "float": {
        const name = JSON.stringify(shape.name)
        const number = this.fast && shape.name === "Float64"
          ? `{ ${x} = r.fastFloat(); if (${x} === undefined) { ${x} = toFloat(r.number(), "Float64"); if (${x} === undefined) fail() } }`
          : `{ ${x} = toFloat(r.number(), ${name}); if (${x} === undefined) fail() }`
        return `${STEP}; t = r.next(); if (t === ${NUMBER}) ${number} else { if (t !== ${VARIANT}) fail(); t = r.tag(); if (r.payload(t) !== ${NO_PAYLOAD}) fail(); ${x} = specialFloat(uncheckedVariant(t)); if (${x} === undefined) fail() }`
      }
      case "decimal":
        return `${STEP}; if (r.next() !== ${NUMBER}) fail(); ${x} = r.number()`
      case "bool":
        return `${STEP}; if (r.next() !== ${VARIANT}) fail(); t = r.tag(); if (r.payload(t) !== ${NO_PAYLOAD}) fail(); ${x} = t === "True" ? true : t === "False" ? false : fail()`
      case "bytes":
        return `${STEP}; if (r.next() !== ${BYTES}) fail(); ${x} = r.bytes()`
      case "enum": {
        const tags = this.ref(shape.tags)
        return `${STEP}; if (r.next() !== ${VARIANT}) fail(); t = r.tag(); if (r.payload(t) !== ${NO_PAYLOAD} || !${tags}.has(t)) fail(); ${x} = t`
      }
      case "tagged": {
        const format = this.ref(shape.format)
        const convert = this.ref(shape.convert)
        return `${STEP}; if (r.next() !== ${VARIANT} || r.tag() !== ${JSON.stringify(shape.tag)} || r.payload(${JSON.stringify(shape.tag)}) !== ${ARGS} || r.next() !== ${STRING}) fail(); t = r.string(); r.endItem(${CLOSE_ARGS}); if (r.more(${CLOSE_ARGS})) fail(); ${x} = ${format}.test(t) ? ${convert}(t) : undefined; if (${x} === undefined) fail()`
      }
      case "any":
        return `${STEP}; ${x} = readAny(r)`
      case "anyTag":
        throw new NotSupported("AnyTag")
      default:
        return `${x} = ${this.read(s)}(r, cx, ${depth})`
    }
  }

  /** The name of the function `(r, cx, depth) => value` of a container schema. */
  read(s: AnySchema): string {
    const known = this.readers.get(s)
    if (known !== undefined) return known
    const name = `r${this.count++}`
    this.readers.set(s, name)
    this.functions.push(`function ${name}(r, cx, depth) {\n  let t\n${this.body(s)}\n}\n`)
    return name
  }

  private body(s: AnySchema): string {
    const shape = shapeOf(s as never) as { kind: string } & Record<string, never> | undefined
    switch (shape?.kind) {
      case "array":
        return `  ${STEP}
  if (r.next() !== ${ARRAY}) fail()
  r.openList()
  const out = []
  let v
  while (r.more(${CLOSE_ARRAY})) {
    ${this.readInto(shape.item, "v", "depth + 1")}
    out.push(v)
    r.endItem(${CLOSE_ARRAY})
  }
  return out`
      case "map":
        return `  ${STEP}
  if (r.next() !== ${RECORD}) fail()
  r.openRecord()
  const out = new Map()
  let v
  for (let key = r.key(); key !== undefined; key = r.key()) {
    const size = out.size
    ${this.readInto(shape.value, "v", "depth + 1")}
    out.set(key, v)
    if (out.size === size) fail()
    r.endField()
  }
  return out`
      case "maybe": {
        const none = this.ref((shape as { none: unknown }).none)
        return `  ${STEP}
  if (r.next() !== ${VARIANT}) fail()
  const tag = r.tag()
  const p = r.payload(tag)
  if (tag === "None" && p === ${NO_PAYLOAD}) return ${none}
  if (tag !== "Some") fail()
  let value
  if (p === ${PAYLOAD_RECORD}) { ${this.readInto(shape.inner, "value", "depth + 1")} }
  else {
    if (p !== ${ARGS}) fail()
    ${this.readInto(shape.inner, "value", "depth + 1")}
    r.endItem(${CLOSE_ARGS})
    if (r.more(${CLOSE_ARGS})) fail()
  }
  return { _tag: "Some", value }`
      }
      case "record":
        return `  ${STEP}
  if (r.next() !== ${RECORD}) fail()
  return ${this.fields(s)}(r, cx, depth, undefined)`
      case "variant":
        return this.variantBody((shape as { open: boolean }).open, (shape as unknown as { cases: () => ReadonlyMap<string, { kind: string; schema?: AnySchema; nests?: boolean; items?: AnySchema[] }> }).cases())
      default:
        throw new NotSupported(`shape ${shape?.kind ?? "written by hand"}`)
    }
  }

  /** A record's fields reader `(r, cx, depth, tag) => object`, as codegen.ts's `fieldsBody`, leaves in place. */
  private fields(s: AnySchema): string {
    const known = this.fieldReaders.get(s)
    if (known !== undefined) return known
    const shape = shapeOf(s as never) as { kind: string; entries: ReadonlyArray<readonly [string, { optional?: boolean }]>; closed: boolean } | undefined
    if (shape?.kind !== "record") throw new NotSupported("a record case that isn't a record")
    const name = `f${this.count++}`
    this.fieldReaders.set(s, name)
    const keys = shape.entries.map(([k]) => k)
    const optional = shape.entries.map(([, x]) => x.optional === true)
    const index = this.ref(new Map(keys.map((k, i) => [k, i])))
    const n = keys.length
    const v = (i: number) => `v${i}`
    const lines: string[] = ["  let t", "  r.openRecord()"]
    if (n > 0) lines.push(`  let ${keys.map((_, i) => `${v(i)} = HOLE`).join(", ")}`)
    lines.push("  let next = 0, unknown", "  for (;;) {", "    let i = -1")
    const inOrder = keys.map((k, i) => (BARE_KEY.test(k) ? `      case ${i}: if (r.keyIs(${JSON.stringify(k)})) i = ${i}; break\n` : "")).join("")
    if (inOrder !== "") lines.push(`    switch (next) {\n${inOrder}    }`)
    lines.push("    if (i < 0) {", "      const key = r.key()", "      if (key === undefined) break", `      i = ${index}.get(key) ?? -1`, "      if (i < 0) {")
    if (shape.closed) lines.push("        fail()")
    else lines.push("        if (unknown === undefined) unknown = new Set()", "        const size = unknown.size", "        unknown.add(key)", "        if (unknown.size === size) fail()", "        readAny(r)", "        r.endField()", "        continue")
    lines.push("      }", "    }")
    if (n > 0) {
      lines.push("    switch (i) {")
      shape.entries.forEach(([, schema], i) => lines.push(`      case ${i}: if (${v(i)} !== HOLE) fail(); ${this.readInto(schema, v(i), "depth + 1")}; break`))
      lines.push("    }")
    }
    lines.push("    next = i + 1", "    r.endField()", "  }")
    const required = keys.map((_, i) => i).filter((i) => !optional[i])
    if (required.length > 0) lines.push(`  if (${required.map((i) => `${v(i)} === HOLE`).join(" || ")}) fail()`)
    const literal = (tagged: boolean) => `{ ${[...(tagged ? ["_tag: tag"] : []), ...keys.map((k, i) => `${literalKey(k)}: ${v(i)}`)].join(", ")} }`
    const whole = `tag === undefined ? ${literal(false)} : ${literal(true)}`
    const optionals = keys.map((_, i) => i).filter((i) => optional[i])
    if (optionals.length === 0) lines.push(`  return ${whole}`)
    else {
      lines.push(`  if (${optionals.map((i) => `${v(i)} !== HOLE`).join(" && ")}) return ${whole}`)
      lines.push("  const out = tag === undefined ? {} : { _tag: tag }")
      keys.forEach((k, i) => {
        const set = k in {} ? `define(out, ${JSON.stringify(k)}, ${v(i)})` : `out${member(k)} = ${v(i)}`
        lines.push(optional[i] ? `  if (${v(i)} !== HOLE) ${set}` : `  ${set}`)
      })
      lines.push("  return out")
    }
    this.functions.push(`function ${name}(r, cx, depth, tag) {\n${lines.join("\n")}\n}\n`)
    return name
  }

  private variantBody(open: boolean, shapes: ReadonlyMap<string, { kind: string; schema?: AnySchema; nests?: boolean; items?: AnySchema[] }>): string {
    if (open) throw new NotSupported("an open variant")
    const tags = [...shapes.keys()]
    const index = this.ref(new Map(tags.map((t, i) => [t, i])))
    const cases = [...shapes.values()].map((c, i) => `    case ${i}: {\n${this.caseRead(c)}\n    }\n`).join("")
    return `  ${STEP}
  if (r.next() !== ${VARIANT}) fail()
  const tag = r.tag()
  switch (${index}.get(tag)) {
${cases}  }
  return fail()`
  }

  private caseRead(c: { kind: string; schema?: AnySchema; nests?: boolean; items?: AnySchema[] }): string {
    switch (c.kind) {
      case "unit":
        return `      return r.payload(tag) === ${NO_PAYLOAD} ? { _tag: tag } : fail()`
      case "record": {
        const fields = this.fields(c.schema!)
        const of = c.nests ? "undefined" : "tag"
        return `      const p = r.payload(tag)
      let out
      if (p === ${PAYLOAD_RECORD}) {
        if (r.next() !== ${RECORD}) fail()
        out = ${fields}(r, cx, depth, ${of})
      } else {
        if (p !== ${ARGS} || r.next() !== ${RECORD}) fail()
        out = ${fields}(r, cx, depth, ${of})
        r.endItem(${CLOSE_ARGS})
        if (r.more(${CLOSE_ARGS})) fail()
      }
      return ${c.nests ? "{ _tag: tag, value: out }" : "out"}`
      }
      case "value":
        return `      const p = r.payload(tag)
      let value
      if (p === ${PAYLOAD_RECORD}) { ${this.readInto(c.schema!, "value", "depth + 1")} }
      else {
        if (p !== ${ARGS}) fail()
        ${this.readInto(c.schema!, "value", "depth + 1")}
        r.endItem(${CLOSE_ARGS})
        if (r.more(${CLOSE_ARGS})) fail()
      }
      return { _tag: tag, value }`
      default:
        throw new NotSupported(`case ${c.kind}`)
    }
  }
}

const num = (n: number): string => (Number.isFinite(n) ? String(n) : n > 0 ? "Infinity" : "-Infinity")

/** A typed parser: `(schema, text) => what h.parse(schema, text) returns`, or throws what it throws. */
export const makeTyped = (cfg: TypedConfig) => {
  const compiled = new WeakMap<AnySchema, Read | null>()
  let rt: ReturnType<typeof runtime> | undefined
  /** Which schemas weren't generated (and why): `parseTyped` uses `h.parse` for them. */
  const notGenerated = new Map<AnySchema, string>()
  /** How often the generic path ran (an error, or a schema not generated). */
  const stats = { fallbacks: 0 }
  const readerOf = (schema: AnySchema): Read | null => {
    let read = compiled.get(schema)
    if (read !== undefined) return read
    try {
      const g = new Generator(cfg.fastNumbers)
      const name = wrapRoot(g, schema)
      read = (new Function("rt", "env", g.source(name)) as (rt: unknown, env: unknown[]) => Read)((rt ??= runtime()), g.env)
    } catch (e) {
      if (!(e instanceof NotSupported)) throw e
      notGenerated.set(schema, e.message)
      read = null
    }
    compiled.set(schema, read)
    return read
  }
  const parse = (schema: AnySchema, text: string): unknown => {
    checkWellFormed(text)
    const read = readerOf(schema)
    if (read !== null) {
      try {
        const cx = decodeContext({}, text.length) as { steps: number; values: never }
        const r = new Reader(text, START, cx.values, false, cfg.flags)
        r.begin()
        if (!r.atEnd()) {
          const value = read(r, cx, 0)
          if (!r.nextTop() && cx.steps <= decodeSteps({}, r.valueCount)) return value
        }
      } catch {
        // The generic path reports it.
      }
    }
    stats.fallbacks++
    return h.parse(schema as never, text, withCodec({}, "generic"))
  }
  return { parse, notGenerated, stats }
}

/** The root reader's name: a container's own function, or a function around a leaf. */
const wrapRoot = (g: Generator, schema: AnySchema): string => {
  const shape = shapeOf(schema as never) as { kind: string } | undefined
  if (shape !== undefined && ["array", "map", "maybe", "record", "variant"].includes(shape.kind)) return g.read(schema)
  const body = g.readInto(schema, "x", "depth")
  const name = "root"
  ;(g as unknown as { functions: string[] }).functions.push(`function ${name}(r, cx, depth) {\n  let t, x\n  ${body}\n  return x\n}\n`)
  return name
}

export const TYPED_VARIANTS: Readonly<Record<string, TypedConfig>> = {
  "T5 one pass, leaves in place": { flags: { scan: false, keyCache: false }, fastNumbers: false },
  "T5 + T1 scan": { flags: { scan: true, keyCache: false }, fastNumbers: false },
  "T5 + T2 key cache": { flags: { scan: false, keyCache: true }, fastNumbers: false },
  "T5 + T4/T8 numbers from digits": { flags: { scan: false, keyCache: false }, fastNumbers: true },
  "T5 + T1 + T2 + T4/T8": { flags: { scan: true, keyCache: true }, fastNumbers: true },
}
