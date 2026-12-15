/** The exported corpus of a source (bench/.out/<source>/corpus/, written by `bench convert`), read as bench/speed/ts reads it. */
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { parse } from "../../../typescript/packages/haus/dist/index.js"

export const REPO = fileURLToPath(new URL("../../../", import.meta.url))
export const SOURCES = ["github-rest", "kubernetes", "geojson"] as const

export interface Corpus {
  readonly source: string
  readonly ids: readonly string[]
  readonly roots: readonly string[]
  readonly haus: readonly string[]
  readonly json: readonly string[]
  readonly schemaText: string
  readonly jsonSchema: unknown
}

export const readCorpus = (source: string): Corpus => {
  const dir = `${process.env.HAUS_BENCH_OUT ?? `${REPO}bench/.out`}/${source}/corpus`
  const read = (f: string) => readFileSync(`${dir}/${f}`, "utf8")
  const index = parse(read("index.haus")) as { fields: Map<string, { items: { fields: Map<string, { value: string }> }[] }> }
  const docs = index.fields.get("documents")!.items.map((d) => ({ id: d.fields.get("id")!.value, root: d.fields.get("root")!.value, file: d.fields.get("file")!.value }))
  return {
    source,
    ids: docs.map((d) => d.id),
    roots: docs.map((d) => d.root),
    haus: docs.map((d) => read(`${d.file}.haus`)),
    json: docs.map((d) => read(`${d.file}.json`)),
    schemaText: read(`${source}.schema.haus`),
    jsonSchema: JSON.parse(read(`${source}.schema.json`)),
  }
}
