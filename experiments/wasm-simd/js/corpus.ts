/**
 * The benchmark corpora, as bench convert exports them
 * (bench/.out/<source>/corpus/, bench/README.md "The exported corpus"):
 * every document as minimised haus and minified JSON, and the schema.
 * HAUS_BENCH_OUT moves the results directory, as in bench/.
 */
import { readFileSync } from "node:fs"
import { join } from "node:path"
import { parse, type HRecord, type Value } from "@haus-fmt/haus/internal"

export const OUT = process.env.HAUS_BENCH_OUT ?? join(import.meta.dirname, "..", "..", "..", "bench", ".out")
export const SOURCES = (process.env.HAUS_BENCH_SOURCES ?? "github-rest,kubernetes,geojson").split(",")

export interface Doc {
  readonly id: string
  readonly root: string
  readonly haus: string
  readonly hausBytes: Uint8Array
  readonly json: string
}

export interface Corpus {
  readonly source: string
  readonly schemaText: string
  readonly docs: readonly Doc[]
  /** Every document as one haus stream (minimised, `a,\nb,\n`). */
  readonly allHaus: string
  /** Every document as one JSON array (minified). */
  readonly allJson: string
}

const field = (v: Value, key: string): Value => {
  const f = (v as HRecord).fields.get(key)
  if (f === undefined) throw new Error(`index.haus: no field ${key}`)
  return f
}
const text = (v: Value): string => {
  if (v.kind !== "string") throw new Error("index.haus: expected a string")
  return v.value
}

export const readCorpus = (source: string): Corpus => {
  const dir = join(OUT, source, "corpus")
  const index = parse(readFileSync(join(dir, "index.haus"), "utf8"))
  const list = field(index, "documents")
  if (list.kind !== "array") throw new Error("index.haus: documents is not an array")
  const docs = list.items.map((d): Doc => {
    const file = text(field(d, "file"))
    const hausBytes = new Uint8Array(readFileSync(join(dir, `${file}.haus`)))
    return {
      id: text(field(d, "id")),
      root: text(field(d, "root")),
      haus: new TextDecoder().decode(hausBytes),
      hausBytes,
      json: readFileSync(join(dir, `${file}.json`), "utf8"),
    }
  })
  return {
    source,
    schemaText: readFileSync(join(dir, text(field(index, "schema"))), "utf8"),
    docs,
    allHaus: readFileSync(join(dir, "all.haus"), "utf8"),
    allJson: readFileSync(join(dir, "all.json"), "utf8"),
  }
}
