/** The outline of a data file (fields, items, variants) and of a schema file (its types). */
import type { HRecord, SchemaFile, Value } from "@haus-fmt/haus/internal"

type Span = readonly [start: number, end: number]

export interface Entry {
  readonly name: string
  readonly detail: string
  readonly kind: Value["kind"] | "type"
  /** The whole entry, and the part of it to select. */
  readonly span: Span
  readonly selection: Span
  readonly children: readonly Entry[]
}

export const outlineOfSchema = (file: SchemaFile): Entry[] =>
  file.definitions.map((d) => {
    const span = [d.offset, d.offset + "type ".length + d.name.length] as const
    return { name: d.name, detail: d.params.join(" "), kind: "type", span, selection: span, children: [] }
  })

/** Which values are secrets (with all inside them): the outline has their place, and nothing of the value. */
type Hidden = (v: Value) => boolean

export function outlineOf(values: readonly Value[], hidden: Hidden = () => false): Entry[] {
  // A single record document shows its fields at the top level.
  const [only] = values
  if (values.length === 1 && only?.kind === "record") return fields(only, inside(only, hidden))
  return values.map((v, i) => entry(v.kind === "variant" && !hidden(v) ? `[${i}] ${v.tag}` : `[${i}]`, v, hidden))
}

const inside = (v: Value, hidden: Hidden): Hidden => (hidden(v) ? () => true : hidden)

const entry = (name: string, v: Value, hidden: Hidden, key?: Span): Entry => {
  const span = [v.start ?? 0, v.end ?? v.start ?? 0] as const
  return { name, detail: hidden(v) ? "" : detail(v), kind: v.kind, span: [key?.[0] ?? span[0], span[1]], selection: key ?? span, children: children(v, inside(v, hidden)) }
}

const fields = (r: HRecord, hidden: Hidden): Entry[] => [...r.fields].map(([k, x]) => entry(k, x, hidden, r.keySpans?.get(k)))

const items = (values: readonly Value[], hidden: Hidden): Entry[] => values.map((x, i) => entry(`[${i}]`, x, hidden))

const children = (v: Value, hidden: Hidden): Entry[] => {
  switch (v.kind) {
    case "record":
      return fields(v, hidden)
    case "array":
      return items(v.items, hidden)
    case "variant": {
      const [first] = v.args
      return v.args.length === 1 && first?.kind === "record" ? fields(first, hidden) : items(v.args, hidden)
    }
    default:
      return []
  }
}

const plural = (n: number, word: string) => `${n} ${word}${n === 1 ? "" : "s"}`

const detail = (v: Value): string => {
  switch (v.kind) {
    case "number": return v.text
    case "string": return JSON.stringify(v.value.length > 40 ? v.value.slice(0, 40) + "…" : v.value)
    case "bytes": return plural(v.bytes.length, "byte")
    case "array": return plural(v.items.length, "item")
    case "record": return plural(v.fields.size, "field")
    case "variant": return v.args.length === 0 ? v.tag : `${v.tag}(…)`
  }
}
