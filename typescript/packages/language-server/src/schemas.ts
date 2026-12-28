/**
 * The schemas of the open files: which one a data file has, its text (from
 * the editor or from disk, read as the package reads schema files), and the
 * compiled schema, kept until a file it was made from changes.
 */
import { existsSync, statSync } from "node:fs"
import { dirname, isAbsolute, join, relative, sep } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import {
  describeType, isHausError, MANIFEST, MAX_SCHEMA_BYTES, quoteText, Schema, Sources as SourcesReader, sourcesOf,
  type HausError, type ReadSourcesOptions, type SchemaFile, type Sources,
} from "@haus-fmt/haus/internal"
import { nodeFiles } from "@haus-fmt/haus/node"
import type { FolderSettings, SchemaInUse, Settings } from "./protocol.js"

/** The schema a data file is checked against: a type of the `.schema.haus` file next to it. A data file never names its schema (spec §14). */
export interface SchemaLink {
  readonly path: string
  readonly type: string
}

/** A schema compiled for the editor: the compiled schema (whose rules a data file's check checks, its packages' included) and its file. */
export interface Compiled {
  readonly schema: Schema
  readonly file: SchemaFile
}

/** An error reading the settings' packages or root, before any import (no place in the file). */
export class SettingsError extends Error {}

/** Why the schema file next to a data file wasn't read. */
class Unread extends Error {}

/** The path of a `file:` URI; undefined for any other (an untitled file, another host). */
export const pathOf = (uri: string): string | undefined => {
  if (!uri.startsWith("file:")) return undefined
  try {
    return fileURLToPath(uri)
  } catch {
    return undefined
  }
}

/** `Root` of the `.schema.haus` file next to a data file, if it is there. */
export function schemaLink(uri: string): SchemaLink | undefined {
  const path = pathOf(uri)
  if (path === undefined) return undefined
  const sibling = path.replace(/\.haus$/, ".schema.haus")
  return sibling !== path && nodeFiles.kind?.(sibling) !== undefined ? { path: sibling, type: "Root" } : undefined
}

/** A network path (`\\host\share`, `//host/share`): never used. */
const isNetworkPath = (path: string): boolean => /^[\\/]{2}/.test(path)

/**
 * An error of the settings, before any import: the build's root (`haus.root`,
 * or the workspace folder) that doesn't contain the file or isn't there, or
 * packages of `haus.packages` that can't be used.
 */
const settingsMessage = (e: HausError): string =>
  `${e.code === "import-outside-root" || e.message.startsWith("the build's root") ? "haus.root" : "haus.packages"}: ${e.message}`

const fileName = (path: string): string => path.split(/[\\/]/).pop()!

/** The files a compiled schema was built from, with their modification times: it is stale when one changes. */
type Stamps = ReadonlyMap<string, string>
const stamp = (file: string): string => {
  try {
    const { mtimeMs, size } = statSync(file)
    return `${mtimeMs}:${size}`
  } catch {
    return "gone"
  }
}
const fresh = (stamps: Stamps): boolean => [...stamps].every(([file, s]) => stamp(file) === s)

export class Schemas {
  /** The settings of each workspace folder, by the folder's path. */
  private settings: Settings = {}
  private readonly compiled = new Map<string, { readonly compiled: Compiled; readonly stamps: Stamps }>()

  /** `openText`: the text of a file open in the editor, by its path (unsaved changes count). */
  constructor(private readonly openText: (path: string) => string | undefined) {}

  /** New settings. The client checked them (trust, inside the workspace folder); network paths are never used. */
  configure(settings: Settings): void {
    this.settings = Object.fromEntries(
      Object.entries(settings).map(([folder, s]) => [folder, { packages: s.packages.filter((p) => !isNetworkPath(p)), root: isNetworkPath(s.root) ? folder : s.root }]),
    )
    this.compiled.clear()
  }

  /**
   * The schema of a data file, compiled; undefined without one. Throws an
   * Error whose message says why it can't be used.
   */
  of(uri: string): (SchemaLink & Compiled) | undefined {
    const link = schemaLink(uri)
    if (link === undefined) return undefined
    const text = this.text(link.path)
    try {
      return { ...link, ...this.compile(text, link.path) }
    } catch (e) {
      if (e instanceof SettingsError || !isHausError(e)) throw e
      throw new Unread(`${fileName(link.path)}: ${e.message}`)
    }
  }

  /** The schema of a data file, if it has one that can be used. */
  usable(uri: string): (SchemaLink & Compiled) | undefined {
    try {
      return this.of(uri)
    } catch (e) {
      if (isUnusable(e)) return undefined
      throw e
    }
  }

  /**
   * The schema file's text: from the editor if it is open (unsaved changes
   * count), else from disk as the package reads a schema file (spec §13.3): a
   * regular file, opened without following a link and without blocking (a FIFO
   * or a device is never read), of at most 1 MiB, UTF-8.
   */
  private text(path: string): string {
    const open = this.openText(path)
    if (open !== undefined) return open
    const shown = quoteText(path, Infinity)
    const kind = nodeFiles.kind?.(path)
    if (kind === undefined) throw new Unread(`schema file not found: ${shown}`)
    if (kind !== "file") throw new Unread(`${shown} is ${kind === "link" ? "a link" : "not a regular file"}: it is not read`)
    // Read at its real path, which nodeFiles.read checks the file opened against (on Linux, /proc/self/fd).
    const dir = nodeFiles.realPath?.(dirname(path))
    const bytes = nodeFiles.read(dir === undefined ? path : join(dir, fileName(path)), MAX_SCHEMA_BYTES)
    if (bytes === undefined) throw new Unread(`${shown} is not a regular file: it is not read`)
    if (bytes.length > MAX_SCHEMA_BYTES) throw new Unread(`${shown} is larger than ${MAX_SCHEMA_BYTES / 1024 / 1024} MiB: it is not read`)
    try {
      return new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes)
    } catch {
      throw new Unread(`${shown} is not UTF-8 text`)
    }
  }

  /**
   * A schema file and its imports (the official packages, built in; packages
   * of `haus.packages`; files next to it), compiled as a program compiles
   * it, every rule loaded, cached by path and text until a file it read changes. Throws SettingsError, or the compile's
   * HausError.
   */
  compile(text: string, path: string): Compiled {
    const key = `${path}\0${text}`
    const hit = this.compiled.get(key)
    if (hit && fresh(hit.stamps)) return hit.compiled
    if (this.compiled.size > 32) this.compiled.clear()
    const stamps = new Map<string, string>()
    const compiled = compiledFrom(this.sources(text, path, (file) => stamps.set(file, stamp(file))))
    this.compiled.set(key, { compiled, stamps })
    return compiled
  }

  /** The sources of the schema file at `path`, with the editor's `text` for it (unsaved changes count). Throws SettingsError. */
  private sources(text: string, path: string, onOpen: (path: string) => void): Sources {
    const read = SourcesReader.readSync(path, nodeFiles, this.optionsFor(path, onOpen))
    if (read._tag === "Failure") throw new SettingsError(settingsMessage(read.failure))
    return sourcesOf({ ...read.success, files: new Map([...read.success.files, [read.success.entry, text]]) })
  }

  /** The settings for the file at `path`: those of the innermost workspace folder that has it, if any. */
  private settingsFor(path: string): FolderSettings | undefined {
    const contains = (folder: string) => {
      const rel = relative(folder, path)
      return rel !== ".." && !rel.startsWith(`..${sep}`) && !isAbsolute(rel)
    }
    const folder = Object.keys(this.settings).filter(contains).sort((a, b) => b.length - a.length)[0]
    return folder === undefined ? undefined : this.settings[folder]
  }

  /**
   * Read options for the schema file at `path`: the packages of `haus.packages`
   * (the official packages are built in; nothing is looked for, packages.md
   * §2). Its relative imports stay inside the build's root (spec §13.3, "The
   * root"): the workspace folder that has the file, or `haus.root`; a file in
   * no workspace folder has its own directory.
   */
  private optionsFor(path: string, onOpen: (path: string) => void): ReadSourcesOptions {
    const settings = this.settingsFor(path)
    const given = settings?.packages ?? []
    return {
      packages: given.filter((p) => existsSync(join(p, MANIFEST))),
      folders: given.filter((p) => !existsSync(join(p, MANIFEST))),
      ...(settings === undefined ? {} : { root: settings.root }),
      onOpen,
    }
  }
}

/** What to show as the schema of a data file: `schema`, or the one that can't be used, and why (`problem`). */
export function inUse(uri: string, schema: Compiled | undefined, problem: string | undefined): SchemaInUse {
  const link = schemaLink(uri)
  if (link === undefined) return { uri }
  const file = { file: fileName(link.path), uri: pathToFileURL(link.path).toString() }
  if (problem !== undefined) return { uri, schema: { ...file, type: link.type, problem } }
  // `type Root = Order` and `type Root = Stream Order` name the type; any other body has only its own name.
  const root = schema?.file.definition(link.type)
  const template = root?.params.length === 0 ? root.template : undefined
  const named = template !== undefined && template.body.kind !== "record" && template.body.kind !== "variant"
  return { uri, schema: { ...file, type: named ? `${template.stream ? "Stream " : ""}${describeType(template.body)}` : link.type } }
}

/** An error that says why a data file's schema can't be used (any other is a bug). */
export const isUnusable = (e: unknown): e is Error => e instanceof Unread || e instanceof SettingsError

const compiledFrom = (sources: Sources): Compiled => {
  const result = Schema.compile(sources)
  if (result._tag === "Failure") throw result.failure
  return { schema: result.success, file: result.success.file }
}

/** A schema file that isn't on disk (an untitled document): its text alone, with the official packages. */
export const compileAlone = (text: string): Compiled =>
  compiledFrom(sourcesOf({ entry: "untitled.schema.haus", files: new Map([["untitled.schema.haus", text]]), id: undefined, failures: new Map(), packages: [], folders: [] }))
