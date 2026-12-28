/** The types a data file could have: those of the schema files in its workspace folder, and of the packages it can use. */
import { OFFICIAL, schemaOutline, type SchemaFile } from "@haus-fmt/haus/internal"
import { dirname, join, relative, sep } from "node:path"
import { pathToFileURL } from "node:url"
import type { Candidate } from "./rank.js"
import { fileName, isUnusable, pathOf, shownType, type Compiled, type Schemas } from "./schemas.js"
import { searchSchemas } from "./search.js"

export interface Candidates {
  readonly candidates: readonly Candidate[]
  readonly partial: boolean
  /** Schema files and packages with errors. */
  readonly unusable: number
}

export const LOAD_LIMITS = {
  /** How long finding and loading the schemas may take, in ms. */
  time: 3000,
} as const

/** The types that can describe a whole file, without those that are only another name for one in the same file (`type Root = Order`). */
export function typesOf(schema: Compiled, names: readonly string[], place: string, from: string, newFile?: (name: string) => string): Candidate[] {
  const { file } = schema
  const root = aliased(file, "Root")
  return names.flatMap((name): Candidate[] => {
    const definition = file.definition(name)
    if (definition === undefined || definition.params.length > 0 || aliased(file, name) !== undefined) return []
    const doc = definition.doc.split("\n")[0]!.trim()
    return [{
      schema,
      name,
      offered: {
        ref: { from, type: name },
        type: shownType(file, name),
        place,
        ...(doc === "" ? {} : { doc }),
        // A data file with the schema file's name has the type `Root` by itself.
        ...(newFile === undefined ? {} : { newFile: newFile(name === "Root" || name === root ? "" : name) }),
      },
    }]
  })
}

/** The type of the same file that `name` is only another name for. */
function aliased(file: SchemaFile, name: string): string | undefined {
  const template = file.definition(name)?.template
  if (template === undefined || template.stream || template.body.kind !== "ref") return undefined
  const { definition } = template.body.instance
  return template.body.instance.args.length === 0 && definition !== template.definition && file.definitions.includes(definition) ? definition.name : undefined
}

/** `OrderLine` as a file's name: `order-line`. */
const kebab = (name: string): string => name.replace(/([a-z0-9])([A-Z])/g, "$1-$2").toLowerCase()

/** The candidates for the data file `uri`, or without one for a new file. Pauses (yields) between files. */
export function* candidatesFor(schemas: Schemas, uri: string | undefined, time: number = LOAD_LIMITS.time): Generator<void, Candidates, void> {
  const until = performance.now() + time
  const path = uri === undefined ? undefined : pathOf(uri)
  const candidates: Candidate[] = []
  let partial = false
  let unusable = 0
  const add = (f: () => Candidate[]): void => {
    try {
      candidates.push(...f())
    } catch (e) {
      if (!isUnusable(e)) throw e
      unusable++
    }
  }
  // A file on disk: its own folder. A new one: any.
  const own = uri === undefined ? undefined : schemas.folderOf(uri)
  for (const folder of own !== undefined ? [own] : path === undefined ? schemas.folders() : []) {
    const search = searchSchemas(folder, path)
    let step = search.next()
    for (; step.done !== true; step = search.next()) {
      if (performance.now() > until) return { candidates, partial: true, unusable }
      yield
    }
    partial ||= step.value.partial
    for (const file of step.value.schemas) {
      if (performance.now() > until) return { candidates, partial: true, unusable }
      add(() => {
        const schema = schemas.compileFile(file)
        const base = fileName(file).slice(0, -".schema.haus".length)
        return typesOf(schema, schema.file.definitions.map((d) => d.name), relative(folder, file).split(sep).join("/"), pathToFileURL(file).toString(),
          (name) => pathToFileURL(join(dirname(file), `${name === "" ? base : kebab(name)}.haus`)).toString())
      })
      yield
    }
  }
  const about = uri ?? "untitled:"
  let given = [...OFFICIAL.values()]
  try {
    given = [...schemas.packagesFor(about).filter((p) => !OFFICIAL.has(p.name)), ...given]
  } catch (e) {
    if (!isUnusable(e)) throw e
    unusable++
  }
  for (const p of given) {
    if (performance.now() > until) return { candidates, partial: true, unusable }
    add(() => {
      // An unreadable schema is still imported: that says why.
      const names = typeNames(p.schema) ?? ["Root"]
      return names.length === 0 ? [] : typesOf(schemas.compileImport(about, p.name, names), names, p.name, p.name)
    })
    yield
  }
  return { candidates, partial, unusable }
}

/** The types a package's schema defines; undefined if it can't be read. */
const typeNames = (schema: string): string[] | undefined => {
  try {
    return schemaOutline(schema).types.map((t) => t.name)
  } catch {
    return undefined
  }
}
