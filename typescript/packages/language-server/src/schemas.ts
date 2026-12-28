/**
 * The schemas of the open files: which one a data file has, its text (from
 * the editor or from disk, read as the package reads schema files), and the
 * compiled schema, kept until a file it was made from changes.
 */
import { existsSync, realpathSync, statSync } from "node:fs"
import { dirname, isAbsolute, join, relative, sep } from "node:path"
import { fileURLToPath, pathToFileURL } from "node:url"
import {
  describeType, isHausError, MANIFEST, MAX_SCHEMA_BYTES, quoteText, Schema, Sources as SourcesReader, sourcesOf,
  type FilesSync, type HausError, type Package, type ReadSourcesOptions, type SchemaFile, type Sources,
} from "@haus-fmt/haus/internal"
import { nodeFiles } from "@haus-fmt/haus/node"
import type { FolderSettings, SchemaInUse, Settings, TypeRef } from "./protocol.js"

/**
 * The schema a data file is checked against: `Root` of the `.schema.haus`
 * file next to it, else the type the user chose for it. A data file never
 * names its schema (spec §14).
 */
export interface SchemaLink {
  /** The schema file, or where a chosen package's type is imported (no file is there). */
  readonly path: string
  readonly type: string
  /** The file's or the package's name, for messages. */
  readonly name: string
  /** The user's choice, if it isn't the schema next to the file. */
  readonly chosen?: TypeRef
}

/** A schema compiled for the editor: the compiled schema (whose rules a data file's check checks, its packages' included) and its file. */
export interface Compiled {
  readonly schema: Schema
  readonly file: SchemaFile
}

/** An error reading the settings' packages or root, before any import (no place in the file). */
export class SettingsError extends Error {}

/** Why a data file's schema can't be used. */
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
  return sibling !== path && nodeFiles.kind?.(sibling) !== undefined ? { path: sibling, type: "Root", name: fileName(sibling) } : undefined
}

/** Whether a type is a package's: its name, instead of a schema file's URI. */
export const ofPackage = (ref: TypeRef): boolean => ref.from.startsWith("@")

/** A network path (`\\host\share`, `//host/share`): never used. */
const isNetworkPath = (path: string): boolean => /^[\\/]{2}/.test(path)

/**
 * An error of the settings, before any import: the build's root (`haus.root`,
 * or the workspace folder) that doesn't contain the file or isn't there, or
 * packages of `haus.packages` that can't be used.
 */
const settingsMessage = (e: HausError): string =>
  `${e.code === "import-outside-root" || e.message.startsWith("the build's root") ? "haus.root" : "haus.packages"}: ${e.message}`

export const fileName = (path: string): string => path.split(/[\\/]/).pop()!

const contains = (folder: string, path: string): boolean => {
  const rel = relative(folder, path)
  return rel !== ".." && !rel.startsWith(`..${sep}`) && !isAbsolute(rel)
}

/** The real path of a directory; undefined when there is none. */
const realDirectory = (dir: string): string | undefined => {
  try {
    return realpathSync(dir)
  } catch {
    return undefined
  }
}

/** A schema file that is only in memory: it imports a package's types, for a data file to be checked with. */
const IMPORTING = "chosen-type.schema.haus"

/** The file system with the text of one more file, at `path`: what it imports is read as for any schema file. */
const withFile = (path: string, text: string): FilesSync => {
  const dir = dirname(path)
  const real = join(realDirectory(dir) ?? dir, fileName(path))
  const here = (p: string): boolean => [path, real].some((q) => relative(q, p) === "")
  return {
    cwd: nodeFiles.cwd!,
    read: (p, limit) => (here(p) ? new TextEncoder().encode(text) : nodeFiles.read(p, limit)),
    list: (d, limit) => {
      const names = nodeFiles.list(d, limit)
      return names !== undefined && here(join(d, fileName(path))) && !names.includes(fileName(path)) ? [fileName(path), ...names] : names
    },
    kind: (p) => (here(p) ? "file" : nodeFiles.kind!(p)),
    realPath: (p) => (here(p) ? real : nodeFiles.realPath!(p)),
  }
}

/** At most this many compiled schemas are kept: more than one look through a project compiles (search.ts). */
const MAX_COMPILED = 256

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
  /** The types chosen for data files without a schema next to them, by the file's path (or URI). In memory only. */
  private readonly choices = new Map<string, TypeRef>()

  /** `openText`: the text of a file open in the editor, by its path (unsaved changes count). */
  constructor(private readonly openText: (path: string) => string | undefined) {}

  /** New settings. The client checked them (trust, inside the workspace folder); network paths are never used. */
  configure(settings: Settings): void {
    this.settings = Object.fromEntries(
      Object.entries(settings).map(([folder, s]) => [folder, { ...s, packages: s.packages.filter((p) => !isNetworkPath(p)), root: isNetworkPath(s.root) ? folder : s.root }]),
    )
    this.compiled.clear()
  }

  /** Check a data file with a type from now on, or with none again. A schema next to the file comes first. */
  choose(uri: string, ref: TypeRef | undefined): void {
    const key = pathOf(uri) ?? uri
    if (ref === undefined) this.choices.delete(key)
    else this.choices.set(key, ref)
  }

  /** The schema of a data file: the one next to it, or else the type chosen for it. */
  link(uri: string): SchemaLink | undefined {
    const beside = schemaLink(uri)
    const chosen = beside === undefined ? this.choices.get(pathOf(uri) ?? uri) : undefined
    if (chosen === undefined) return beside
    if (ofPackage(chosen)) return { path: this.importingPath(uri), type: chosen.type, name: chosen.from, chosen }
    const path = pathOf(chosen.from) ?? chosen.from
    return { path, type: chosen.type, name: fileName(path), chosen }
  }

  /**
   * The schema of a data file, compiled; undefined without one. Throws an
   * Error whose message says why it can't be used.
   */
  of(uri: string): (SchemaLink & Compiled) | undefined {
    const link = this.link(uri)
    if (link === undefined) return undefined
    return { ...link, ...(link.chosen === undefined ? this.compileFile(link.path) : this.compileType(uri, link.chosen)) }
  }

  /** The schema file or package of `ref`, for the data file `uri`. Throws an Error whose message says why it can't be used. */
  compileType(uri: string, ref: TypeRef): Compiled {
    if (ofPackage(ref)) return this.compileImport(uri, ref.from, [ref.type])
    const path = pathOf(ref.from)
    if (path === undefined || !path.endsWith(".schema.haus") || !this.searchable(path)) throw new Unread(`${fileName(ref.from)} is not in a folder you trust: it is not read`)
    return this.compileFile(path)
  }

  /** The schema file at `path`, read and compiled. Throws an Error whose message says why it can't be used. */
  compileFile(path: string): Compiled {
    const text = this.text(path)
    return named(fileName(path), () => this.compile(text, path))
  }

  /** Types of a package the data file `uri` can use (built in, or of `haus.packages`), as a schema that imports them. */
  compileImport(uri: string, name: string, types: readonly string[]): Compiled {
    const text = `import ${name} (${types.join(", ")})\n`
    const path = this.importingPath(uri)
    return named(name, () => (this.settingsFor(path) === undefined ? compileAlone(text) : this.compile(text, path, withFile(path, text))))
  }

  /** The packages of `haus.packages` for the data file `uri`. Throws SettingsError when they can't be read. */
  packagesFor(uri: string): readonly Package[] {
    const path = this.importingPath(uri)
    if (this.settingsFor(path) === undefined) return []
    const { packages, folders } = this.sources("", path, () => {}, withFile(path, ""))
    // A package given by its directory is used instead of one with its name in a folder.
    return [...new Map([...folders.flatMap((f) => f.packages), ...packages].map((p) => [p.name, p])).values()]
  }

  /** The workspace folder to look for schemas in for the data file `uri`: the innermost that has it, if it is trusted. */
  folderOf(uri: string): string | undefined {
    const folder = this.folderFor(pathOf(uri) ?? "")
    return folder !== undefined && this.settings[folder]!.search === true ? folder : undefined
  }

  /** Every workspace folder that may be looked through. */
  folders(): readonly string[] {
    return Object.keys(this.settings).filter((f) => this.settings[f]!.search === true)
  }

  /** Whether a schema file really is in a folder that may be looked through, links resolved. */
  private searchable(path: string): boolean {
    const dir = realDirectory(dirname(path))
    return dir !== undefined && this.folders().some((f) => contains(realDirectory(f) ?? f, dir))
  }

  /** Where the schema that imports a package's types would be: in the data file's folder and its root (`haus.root`), so that it has the folder's packages. */
  private importingPath(uri: string): string {
    const folder = this.folderFor(pathOf(uri) ?? "") ?? (pathOf(uri) === undefined ? this.folders()[0] : undefined)
    if (folder === undefined) return IMPORTING
    const { root } = this.settings[folder]!
    return join(contains(folder, root) ? root : folder, IMPORTING)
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
  compile(text: string, path: string, files: FilesSync = nodeFiles): Compiled {
    const key = `${path}\0${text}`
    const hit = this.compiled.get(key)
    if (hit && fresh(hit.stamps)) return hit.compiled
    if (this.compiled.size >= MAX_COMPILED) this.compiled.clear()
    const stamps = new Map<string, string>()
    const compiled = compiledFrom(this.sources(text, path, (file) => stamps.set(file, stamp(file)), files))
    this.compiled.set(key, { compiled, stamps })
    return compiled
  }

  /** The sources of the schema file at `path`, with the editor's `text` for it (unsaved changes count). Throws SettingsError. */
  private sources(text: string, path: string, onOpen: (path: string) => void, files: FilesSync): Sources {
    const read = SourcesReader.readSync(path, files, this.optionsFor(path, onOpen))
    if (read._tag === "Failure") throw new SettingsError(settingsMessage(read.failure))
    return sourcesOf({ ...read.success, files: new Map([...read.success.files, [read.success.entry, text]]) })
  }

  /** The settings for the file at `path`: those of the innermost workspace folder that has it, if any. */
  private settingsFor(path: string): FolderSettings | undefined {
    const folder = this.folderFor(path)
    return folder === undefined ? undefined : this.settings[folder]
  }

  /** The innermost workspace folder that has `path`. */
  private folderFor(path: string): string | undefined {
    return isAbsolute(path) ? Object.keys(this.settings).filter((folder) => contains(folder, path)).sort((a, b) => b.length - a.length)[0] : undefined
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

/** A type as the user knows it: `Order`, `Stream Event`; or its own name, where that is all it has (a record, a variant). */
export function shownType(file: SchemaFile, type: string): string {
  // `type Root = Order` and `type Root = Stream Order` name the type; any other body has only its own name.
  const definition = type === "Root" ? file.definition(type) : undefined
  const template = definition?.params.length === 0 ? definition.template : undefined
  const named = template !== undefined && template.body.kind !== "record" && template.body.kind !== "variant"
  return named ? `${template.stream ? "Stream " : ""}${describeType(template.body)}` : type
}

/** What to show as the schema of a data file: `schema`, or the one that can't be used, and why (`problem`). */
export function inUse(uri: string, link: SchemaLink | undefined, schema: Compiled | undefined, problem: string | undefined): SchemaInUse {
  if (link === undefined) return { uri }
  return {
    uri,
    schema: {
      type: schema === undefined ? link.type : shownType(schema.file, link.type),
      file: link.name,
      ...(link.chosen !== undefined && ofPackage(link.chosen) ? {} : { uri: pathToFileURL(link.path).toString() }),
      ...(link.chosen === undefined ? {} : { chosen: true as const }),
      ...(problem === undefined ? {} : { problem }),
    },
  }
}

/** An error that says why a data file's schema can't be used (any other is a bug). */
export const isUnusable = (e: unknown): e is Error => e instanceof Unread || e instanceof SettingsError

/** `f`, its schema's errors with the name of the file or package they are in. */
const named = (name: string, f: () => Compiled): Compiled => {
  try {
    return f()
  } catch (e) {
    if (e instanceof SettingsError || !isHausError(e)) throw e
    throw new Unread(`${name}: ${e.message}`)
  }
}

const compiledFrom = (sources: Sources): Compiled => {
  const result = Schema.compile(sources)
  if (result._tag === "Failure") throw result.failure
  return { schema: result.success, file: result.success.file }
}

/** A schema file that isn't on disk (an untitled document): its text alone, with the official packages. */
export const compileAlone = (text: string): Compiled =>
  compiledFrom(sourcesOf({ entry: "untitled.schema.haus", files: new Map([["untitled.schema.haus", text]]), id: undefined, failures: new Map(), packages: [], folders: [] }))
