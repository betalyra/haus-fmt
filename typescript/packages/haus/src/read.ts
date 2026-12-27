/**
 * Reading schema files and packages (core §13.3, packages.md §2): the only
 * step of the package layer that touches files, written once and with no
 * I/O of its own. Each read is a walk, a generator that asks for files
 * (`FileRequest`) and is answered by a driver: `Sources.read` and
 * `Sources.readSync` answer from a `Files`, `@haus-fmt/effect` from Effect's
 * `FileSystem`. Each read gives plain data, `Sources` and `Package` values,
 * which `Schema.compile` takes; compiling reads nothing.
 *
 *   const sources = await Sources.read("order.schema.haus", nodeFiles, { packages: ["../vendor/acme"], folders: ["../schemas"] })
 *   const acme = await readPackage("../vendor/acme", nodeFiles)        // Result<Package, HausError>
 *   const folder = await readPackages("../schemas", nodeFiles)         // Result<Folder, HausError>
 *
 * Nothing is looked for (packages.md §2): packages come only from the
 * directories and folders given, never from `node_modules`, a directory
 * above the schema, global locations or the network. The official packages
 * are built in and need no reading.
 *
 * The file rules of core §13.3 apply here:
 *
 * - The entry file's real path is read; relative imports stay inside the
 *   build's root (its directory, or the `root` option, relative to it): an
 *   import whose `..` names go above it is `import-outside-root`, before
 *   anything is looked at. Each name of a relative import must be listed by
 *   its directory with that spelling and must not be a symbolic link; a file
 *   inside a package's directory is `package-path`. Failures of relative
 *   imports are kept in the sources and reported at the import when compiling.
 * - Every file read is a regular file, read once by its real path whatever
 *   roles it has: the entry file, relative imports, a package's
 *   `package.haus`, `schema.haus` and the `package.json` beside a package
 *   given explicitly (read leniently, for its version only). `package.haus`
 *   and `schema.haus` are spelled exactly. How a file is opened (no link
 *   followed at its last name, the file opened the one looked at, no
 *   blocking) is the file access's part: `nodeFiles` does it on Node and Bun.
 * - What one read reads and lists together is limited (`MAX_BUILD_BYTES`,
 *   `MAX_BUILD_ENTRIES`): it stops there, `too-many-files`.
 *
 * Messages show paths relative to the root (or, for packages, to the
 * directory given's parent), never absolute ones.
 */
import type { Folder, ReadFailure, Sources } from "./compile.js"
import { HausPackageError, isHausError, type ErrorCode, type HausError } from "./errors.js"
import type { FileKind, Files, FilesSync } from "./files.js"
import { MAX_MANIFEST_BYTES, packageOf, readManifest, SEMVER, type Package } from "./package.js"
import { basename, dirname, inside, isAbsolute, join, relative, resolve } from "./paths.js"
import { Result } from "./result.js"
import { BuildTooLargeError, MAX_BUILD_BYTES, MAX_BUILD_ENTRIES, MAX_SCHEMA_BYTES, ModuleError, quoteText, schemaOutline } from "./schema-file.js"
import { quotePath } from "./chars.js"

/** A schema package's manifest. */
export const MANIFEST = "package.haus"
/** A schema package's schema file, next to its manifest. */
export const PACKAGE_SCHEMA = "schema.haus"
/** The largest package.json read, in bytes (spec §13.3). */
export const MAX_PACKAGE_JSON_BYTES = 1024 * 1024
/** The most entries a folder of packages may have (spec §13.3). */
export const MAX_FOLDER_ENTRIES = 4096
/** The most bytes read from any file: the largest limit, so one read serves every role (spec §13.3). */
export const MAX_READ = Math.max(MAX_MANIFEST_BYTES, MAX_SCHEMA_BYTES, MAX_PACKAGE_JSON_BYTES)
/** The most schema files of one schema, the entry file included (spec §13.3). */
const MAX_FILES = 256
const PACKAGE_JSON = "package.json"
const EXTENSION = ".schema.haus"

/** A name of a path as an import spells it (grammar.ebnf `path_name`). */
const PATH_NAME = /^[A-Za-z0-9_-][A-Za-z0-9_.-]*$/

/**
 * The names on the entry file's path from the root (`app/order.schema.haus`),
 * its directories and its own name, are path names as an import spells them,
 * so that every id has one form (core §13.3, packages.identity.entry-names):
 * else `import-not-found`, naming the first that isn't, before the file is read.
 */
export const checkEntryNames = (path: string): void => {
  const name = path.split("/").find((n) => !PATH_NAME.test(n))
  if (name !== undefined) {
    throw new HausPackageError(`"${quoteText(name)}" on the entry file's path is not a name an import can spell (a letter, digit, _ or - first, then letters, digits, _ . -): its types would have no id`, "import-not-found")
  }
}

/** A schema file: `*.schema.haus`, or a package's `schema.haus` (`/` or `\` before it). */
export const isSchemaFile = (path: string): boolean => path.endsWith(EXTENSION) || path.split(/[\\/]/).pop() === PACKAGE_SCHEMA

// ── the walk's requests ──────────────────────────────────────

/**
 * What a walk asks of the file access, one at a time: the answer is what the
 * `Files` method of the same name gives, or `UNANSWERED` when the access has
 * no such method (`kind`, `realPath`). A failure of the access is thrown
 * into the walk (`Generator.throw`).
 */
export type FileRequest =
  | { readonly op: "read"; readonly path: string; readonly limit: number }
  | { readonly op: "list"; readonly path: string; readonly limit: number }
  | { readonly op: "kind"; readonly path: string }
  | { readonly op: "realPath"; readonly path: string }

/** The answer to a `kind` or `realPath` request the file access can't give. */
export const UNANSWERED: unique symbol = Symbol("haus/unanswered")

/** A read: a generator of file requests whose result is the read's. */
export type Walk<A> = Generator<FileRequest, Result<A, HausError>, unknown>

type Step<A> = Generator<FileRequest, A, unknown>

const ask = function* <A>(request: FileRequest): Step<A | typeof UNANSWERED> {
  return (yield request) as A | typeof UNANSWERED
}

/** The answer of `files` to one request: what a driver does. */
const answer = (files: Files, r: FileRequest): unknown => {
  switch (r.op) {
    case "read":
      return files.read(r.path, r.limit)
    case "list":
      return files.list(r.path, r.limit)
    case "kind":
      return files.kind === undefined ? UNANSWERED : files.kind(r.path)
    case "realPath":
      return files.realPath === undefined ? UNANSWERED : files.realPath(r.path)
  }
}

/** Run a walk on file access that answers at once. */
export const runSync = <A>(walk: Walk<A>, files: FilesSync): Result<A, HausError> => {
  let step = walk.next()
  while (step.done !== true) {
    let got: unknown
    try {
      got = answer(files, step.value)
    } catch (e) {
      step = walk.throw(e)
      continue
    }
    step = walk.next(got)
  }
  return step.value
}

/** Run a walk on file access that may answer with Promises. Rejects only for a bug. */
export const runAsync = async <A>(walk: Walk<A>, files: Files): Promise<Result<A, HausError>> => {
  let step = walk.next()
  while (step.done !== true) {
    let got: unknown
    try {
      got = await answer(files, step.value)
    } catch (e) {
      step = walk.throw(e)
      continue
    }
    step = walk.next(got)
  }
  return step.value
}

/** A thrown read error as a HausError. */
const asHausError = (e: unknown): HausError | undefined =>
  isHausError(e) ? e : e instanceof ModuleError ? new HausPackageError(e.message, e.code) : e instanceof Error && !(e instanceof TypeError || e instanceof RangeError) ? new HausPackageError(e.message, "import-not-found") : undefined

/** A walk of `body`: every read error as a Result's failure (a HausError); anything else (a bug) is thrown on. */
const walking = function* <A>(body: () => Step<A>): Walk<A> {
  try {
    return Result.succeed(yield* body())
  } catch (e) {
    const failure = asHausError(e)
    if (failure === undefined) throw e
    return Result.fail(failure)
  }
}

// ── the file access, as a walk sees it ───────────────────────

type Read =
  | { readonly kind: "missing" }
  | { readonly kind: "link" }
  | { readonly kind: "special" }
  | { readonly kind: "large" }
  | { readonly kind: "file"; readonly text: string }

type Opened =
  | { readonly kind: "special" }
  | { readonly kind: "invalid" }
  | { readonly kind: "file"; readonly size: number; readonly text: string | undefined }

/** What one read has read: files, by real path, each opened at most once whatever roles it has (spec §13.3), and directory listings. */
interface Reader {
  /** The directory messages show paths from (a real path). */
  readonly root: string
  readonly cwd: string
  readonly opened: Map<string, Opened>
  readonly listings: Map<string, ReadonlySet<string> | undefined>
  /** What it may still read and list. */
  readonly left: { bytes: number; entries: number }
  readonly onOpen: ((path: string) => void) | undefined
}

const readerAt = (root: string, cwd: string, onOpen?: (path: string) => void): Reader => ({
  root, cwd, opened: new Map(), listings: new Map(), left: { bytes: MAX_BUILD_BYTES, entries: MAX_BUILD_ENTRIES }, onOpen,
})

/** `path` (absolute) relative to `root`, with `/`: `app/x.schema.haus`, `../vendor/x`; absolute only on another drive. */
const fromRoot = (root: string, path: string): string => {
  const r = relative(root, path)
  if (r === "") return "."
  return isAbsolute(r) ? path : r
}

/** A path in a message: relative to the root, escaped, at up to 256 characters (spec §9.2). */
const shown = (r: Reader, path: string): string => quotePath(fromRoot(r.root, path))

/** The text of a file read: UTF-8, as every haus file (spec §1), or undefined. */
const utf8 = (bytes: Uint8Array): string | undefined => {
  try {
    return new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes)
  } catch {
    return undefined
  }
}

/** The names in `dir`, the first `limit + 1` or all. */
const listed = function* (dir: string, limit: number): Step<readonly string[] | undefined> {
  try {
    return (yield { op: "list", path: dir, limit }) as readonly string[] | undefined
  } catch {
    return undefined
  }
}

/** The names in `dir`, listed once per read, and counted. */
const list = function* (r: Reader, dir: string): Step<ReadonlySet<string> | undefined> {
  if (r.listings.has(dir)) return r.listings.get(dir)
  const all = yield* listed(dir, r.left.entries)
  if (all !== undefined) {
    if (all.length > r.left.entries) throw new BuildTooLargeError("entries")
    r.left.entries -= all.length
  }
  const names = all && new Set(all)
  r.listings.set(dir, names)
  return names
}

/** `dir` lists `name`, spelled so (spec §13.3, "Spelling"). */
const has = function* (r: Reader, dir: string, name: string): Step<boolean> {
  return (yield* list(r, dir))?.has(name) ?? false
}

/** What is at `path`, its last name not followed; from the listings where the file access can't say (a store without links). */
const kindOf = function* (r: Reader, path: string): Step<FileKind | undefined> {
  const got = yield* ask<FileKind | undefined>({ op: "kind", path })
  if (got !== UNANSWERED) return got
  if (!(yield* has(r, dirname(path), basename(path)))) return undefined
  return (yield* list(r, path)) === undefined ? "file" : "directory"
}

/** The real path of `path`, or undefined when it doesn't exist (`path` itself where the file access has no links). */
const realPathOf = function* (path: string): Step<string | undefined> {
  const got = yield* ask<string | undefined>({ op: "realPath", path })
  return got === UNANSWERED ? path : got
}

/** The real path of `path` when it exists, else `path`. */
const real = function* (path: string): Step<string> {
  try {
    return (yield* realPathOf(path)) ?? path
  } catch {
    return path
  }
}

/**
 * Open the file at `key` (a real directory and a name): what is there, and
 * its text, counted, when it is a regular file of at most `MAX_READ` bytes
 * and of those the read may still read (else the read stops).
 */
const open = function* (r: Reader, key: string): Step<Opened | { readonly kind: "missing" } | { readonly kind: "link" }> {
  const kind = yield* kindOf(r, key)
  if (kind === undefined) return { kind: "missing" }
  if (kind === "link") return { kind: "link" }
  if (kind !== "file") return { kind: "special" }
  // The file access opens it as a regular file, without following a link; a file that changed since is not one.
  const bytes = (yield { op: "read", path: key, limit: Math.min(MAX_READ, r.left.bytes) }) as Uint8Array | undefined
  if (bytes === undefined) return { kind: "special" }
  if (bytes.length > MAX_READ) return { kind: "file", size: bytes.length, text: undefined }
  if (bytes.length > r.left.bytes) throw new BuildTooLargeError("bytes")
  r.left.bytes -= bytes.length
  const text = utf8(bytes)
  return text === undefined ? { kind: "invalid" } : { kind: "file", size: bytes.length, text }
}

/** The file at `path`, read at most once by its real path, as one of at most `limit` bytes. */
const readFile = function* (r: Reader, path: string, limit: number): Step<Read> {
  const dir = yield* realPathOf(dirname(resolve(r.cwd, path)))
  if (dir === undefined) return { kind: "missing" }
  // The path was checked name by name, its directory a real one: if that now resolves elsewhere, a directory on
  // it was swapped for a link since (core §13.3, packages.files.walk-by-handle), and nothing is read. The file
  // access then checks the file it opens against this path where it can (nodeFiles on Linux, /proc/self/fd).
  if (dir !== dirname(resolve(r.cwd, path))) return { kind: "missing" }
  const key = join(dir, basename(path))
  let o = r.opened.get(key)
  if (o === undefined) {
    const got = yield* open(r, key)
    if (got.kind === "missing" || got.kind === "link") return got
    r.onOpen?.(key)
    r.opened.set(key, got)
    o = got
  }
  if (o.kind === "special") return o
  if (o.kind === "invalid") throw new ModuleError("invalid-utf8", `${shown(r, key)} is not UTF-8 text`)
  if (o.text === undefined || o.size > limit) return { kind: "large" }
  return { kind: "file", text: o.text }
}

const ancestors = function* (dir: string): Generator<string> {
  for (let d = dir; ; d = dirname(d)) {
    yield d
    if (dirname(d) === d) return
  }
}

const notRegular = (r: Reader, what: string, path: string, read: Read): never => {
  throw new ModuleError(
    "package-path",
    read.kind === "link"
      ? `${what} ${shown(r, path)} is a symbolic link: a package's files must be regular files, not links. It is not read`
      : `${what} ${shown(r, path)} is not a regular file. It is not read`,
  )
}

// ── packages ─────────────────────────────────────────────────

/** The `version` of the package.json beside a package's manifest, read leniently (packages.md §4): one that can't be read gives none. */
const packageJsonVersion = function* (r: Reader, dir: string): Step<unknown> {
  if (!(yield* has(r, dir, PACKAGE_JSON))) return undefined
  let got: Read
  try {
    got = yield* readFile(r, join(dir, PACKAGE_JSON), MAX_PACKAGE_JSON_BYTES)
  } catch (e) {
    if (e instanceof ModuleError && e.code === "invalid-utf8") return undefined
    throw e
  }
  if (got.kind !== "file") return undefined
  try {
    const json: unknown = JSON.parse(got.text)
    return typeof json === "object" && json !== null && !Array.isArray(json) ? (json as Record<string, unknown>).version : undefined
  } catch {
    return undefined
  }
}

/** The `package-version` message if the package.json gives another version than the manifest, quoted only when it is a version. */
const versionMismatch = (p: { readonly name: string; readonly version: string }, npmVersion: unknown, where: string): string | undefined => {
  if (typeof npmVersion !== "string" || npmVersion === p.version) return undefined
  const theirs = SEMVER.test(npmVersion) ? `version ${quoteText(npmVersion)}` : "a version that is not a semantic version"
  return `${p.name}: its package.haus says version ${quoteText(p.version)}, its package.json ${theirs} (${where})`
}

/** `kindOf`, a failure as nothing there. */
const kindOrNone = function* (r: Reader, path: string): Step<FileKind | undefined> {
  try {
    return yield* kindOf(r, path)
  } catch (e) {
    if (e instanceof BuildTooLargeError) throw e
    return undefined
  }
}

/**
 * The package in the real directory `dir` (core §13.3): its manifest and
 * schema, regular files of at most 64 KiB and 1 MiB, spelled exactly; a
 * package.json beside it whose version differs is `package-version`
 * (packages.md §4). Throws ModuleError or HausPackageError; `shownAs` names
 * the directory in messages.
 */
const packageIn = function* (r: Reader, dir: string, shownAs: string, origin: "directory" | "folder"): Step<Package> {
  const manifestPath = join(dir, MANIFEST)
  const got: Read = (yield* has(r, dir, MANIFEST)) ? yield* readFile(r, manifestPath, MAX_MANIFEST_BYTES) : { kind: "missing" }
  if (got.kind === "missing") throw new ModuleError("import-not-found", `${shownAs} is not a schema package: it has no ${MANIFEST}`)
  if (got.kind === "link" || got.kind === "special") return notRegular(r, "the manifest", manifestPath, got)
  if (got.kind === "large") throw new ModuleError("package-manifest", `${shownAs}/${MANIFEST} is not a valid manifest: it is larger than ${MAX_MANIFEST_BYTES / 1024} KiB`)
  const manifest = readManifest(got.text, `${shownAs}/${MANIFEST}`)
  const mismatch = versionMismatch(manifest, yield* packageJsonVersion(r, dir), shownAs)
  if (mismatch !== undefined) throw new ModuleError("package-version", mismatch)
  const schemaPath = join(dir, PACKAGE_SCHEMA)
  const schema: Read = (yield* has(r, dir, PACKAGE_SCHEMA)) ? yield* readFile(r, schemaPath, MAX_SCHEMA_BYTES) : { kind: "missing" }
  if (schema.kind === "missing") throw new ModuleError("import-not-found", `${manifest.name} has no ${PACKAGE_SCHEMA} next to its manifest (${shownAs})`)
  if (schema.kind === "link" || schema.kind === "special") return notRegular(r, `${manifest.name}: its ${PACKAGE_SCHEMA}`, schemaPath, schema)
  if (schema.kind === "large") throw new ModuleError("file-too-large", `${manifest.name}: its ${PACKAGE_SCHEMA} is larger than ${MAX_SCHEMA_BYTES / 1024 / 1024} MiB. It is not read`)
  return packageOf({ manifest: got.text, schema: schema.text }, { kind: origin, path: shownAs })
}

/** A directory given (a package, a folder of packages, the build's root), resolved against `base`: its real path. */
const givenDirectory = function* (r: Reader, base: string, path: string, what: string): Step<string> {
  const dir = resolve(base, path)
  let at: string | undefined
  try {
    at = yield* realPathOf(dir)
    if (at !== undefined && (yield* kindOf(r, at)) !== "directory") at = undefined
  } catch (e) {
    if (e instanceof BuildTooLargeError) throw e
    at = undefined
  }
  if (at === undefined) throw new ModuleError("import-not-found", `the ${what} ${shown(r, dir)} doesn't exist`)
  return at
}

/** The working directory of `files`. */
const cwdOf = (files: { readonly cwd?: string | undefined }): string => resolve("/", files.cwd ?? "/")

/**
 * The walk reading the schema package in the directory `dir` (relative to
 * `cwd`): its manifest and schema, and the version of a
 * package.json beside it.
 */
export const packageWalk = (dir: string, cwd: string): Walk<Package> =>
  walking(function* () {
    const r = readerAt(dirname(yield* real(resolve(cwd, dir))), cwd)
    const at = yield* givenDirectory(r, cwd, dir, "package directory")
    return yield* packageIn(r, at, shown(r, at), "directory")
  })

/**
 * Read the schema package in the directory `dir` (core §13.3, packages.md
 * §2): its manifest and schema, and the version of a
 * package.json beside it. Its rules are in its schema.
 *
 *   const acme = await readPackage("vendor/acme", nodeFiles)
 */
export const readPackage = (dir: string, files: Files): Promise<Result<Package, HausError>> => runAsync(packageWalk(dir, cwdOf(files)), files)

/**
 * The packages of a folder (packages.md §2): each direct subdirectory with a
 * `package.haus`. One whose manifest can't be read or whose package.json
 * gives another version is skipped, and named (by the folder's last name and
 * its own) when an import isn't found.
 */
const folderIn = function* (r: Reader, folder: string): Step<Folder> {
  const name = basename(folder)
  const packages: Package[] = []
  const skipped: string[] = []
  // Its entries have a limit of their own, and don't count among those of the other directories.
  const all = r.listings.get(folder) ?? (yield* listed(folder, MAX_FOLDER_ENTRIES))
  const names = all && new Set(all)
  if (names === undefined) throw new ModuleError("import-not-found", `the folder of packages ${shown(r, folder)} can't be listed`)
  if (names.size > MAX_FOLDER_ENTRIES) throw new ModuleError("too-many-files", `the folder of packages ${shown(r, folder)} has more than ${MAX_FOLDER_ENTRIES} entries`)
  r.listings.set(folder, names)
  for (const entry of [...names].sort()) {
    let dir: string | undefined
    try {
      dir = yield* realPathOf(join(folder, entry))
      if (dir === undefined || (yield* kindOf(r, dir)) !== "directory" || !(yield* has(r, dir, MANIFEST))) continue
    } catch (e) {
      if (e instanceof BuildTooLargeError) throw e
      continue
    }
    const shownAs = `${name}/${entry}`
    try {
      packages.push(yield* packageIn(r, dir, quotePath(shownAs), "folder"))
    } catch (e) {
      if (!(e instanceof Error) || e instanceof BuildTooLargeError) throw e
      skipped.push(`${quotePath(shownAs)} (${e.message})`)
    }
  }
  return { path: shown(r, folder), packages, skipped }
}

/** The walk reading a folder of packages (relative to `cwd`). */
export const folderWalk = (folder: string, cwd: string): Walk<Folder> =>
  walking(function* () {
    const r = readerAt(dirname(yield* real(resolve(cwd, folder))), cwd)
    return yield* folderIn(r, yield* givenDirectory(r, cwd, folder, "folder of packages"))
  })

/** Read a folder of packages (packages.md §2): its packages, and the subdirectories skipped. */
export const readPackages = (folder: string, files: Files): Promise<Result<Folder, HausError>> => runAsync(folderWalk(folder, cwdOf(files)), files)

// ── sources ──────────────────────────────────────────────────

export interface ReadSourcesOptions {
  /**
   * The build's root (core §13.3, "The root"), relative to the entry file's
   * directory: relative imports can't go above it. Default: the entry
   * file's directory. It must contain the entry file.
   */
  readonly root?: string
  /** Package directories given explicitly (packages.md §2), relative to the working directory. */
  readonly packages?: readonly string[]
  /** Folders of packages, relative to the working directory: each subdirectory with a `package.haus` is a package. */
  readonly folders?: readonly string[]
  /** Called with the real path of each file opened (each once): for tests and tools that list what a schema read. */
  readonly onOpen?: (path: string) => void
}

/** How many `..` names a path starts with (grammar `path`: only at its start). */
const upCount = (module: string): number => /^(?:\.\.\/)*/.exec(module)![0].length / 3

/**
 * The walk down a relative import's names from the real directory `dir`
 * (spec §13.3): each name listed by its directory with that spelling, none a
 * symbolic link, each but the last a directory. The path reached has no links.
 */
const walkDown = function* (r: Reader, dir: string, names: readonly string[], path: string): Step<string> {
  const notFound = (why: string): never => {
    throw new Error(`file not found: ${path} (${why})`)
  }
  let current = dir
  for (const [i, name] of names.entries()) {
    const quoted = `"${quotePath(name)}"`
    const listed = yield* list(r, current)
    if (listed === undefined) return notFound(`${shown(r, current)} can't be listed, so how ${quoted} is spelled in it can't be checked`)
    if (!listed.has(name)) notFound(`its directory doesn't list ${quoted} with that spelling`)
    const at = join(current, name)
    const kind = yield* kindOrNone(r, at)
    if (kind === undefined) return notFound(`${quoted} can't be looked at`)
    if (kind === "link") throw new Error(`${path}: ${quoted} on its path is a symbolic link: a relative import follows no link, and nothing behind it is read`)
    if (i < names.length - 1 && kind !== "directory") notFound(`${quoted} is not a directory`)
    current = at
  }
  return current
}

/** The text of the schema file at `path` (a regular file of at most 1 MiB), else the error of an import of it. */
const schemaFileText = function* (r: Reader, path: string, code: ErrorCode = "import-not-found"): Step<string> {
  const got = yield* readFile(r, path, MAX_SCHEMA_BYTES)
  if (got.kind === "missing" || got.kind === "link") throw new ModuleError(code, `file not found: ${shown(r, path)}`)
  if (got.kind === "special") throw new ModuleError(code, `${shown(r, path)} is not a regular file. It is not read`)
  if (got.kind === "large") throw new ModuleError("file-too-large", `${shown(r, path)} is larger than ${MAX_SCHEMA_BYTES / 1024 / 1024} MiB. It is not read`)
  return got.text
}

/** Sources from checked parts (as `sourcesOf`, without its module: reading comes before compiling). */
const sourcesFrom = (parts: Omit<Sources, "_tag">): Sources => Object.freeze({ _tag: "Sources", ...parts })

const sourcesAt = function* (path: string, cwd: string, options: ReadSourcesOptions): Step<Sources> {
  const key = yield* real(resolve(cwd, path))
  const entryDir = dirname(key)
  const root = options.root === undefined ? entryDir : yield* givenDirectory(readerAt(entryDir, cwd), entryDir, options.root, "build's root")
  const r = readerAt(root, cwd, options.onOpen)
  if (!inside(root, key)) {
    throw new ModuleError("import-outside-root", `the build's root (${quotePath(fromRoot(entryDir, root))} from the entry file's directory) doesn't contain the entry file (${shown(r, key)}): give a root that does`)
  }
  checkEntryNames(fromRoot(root, key))
  if (!(yield* has(r, entryDir, basename(key)))) throw new ModuleError("import-not-found", `schema file not found: ${shown(r, key)}`)
  const texts = new Map<string, string>()
  const failures = new Map<string, ReadFailure>()
  const packages: Package[] = []
  const entry = fromRoot(root, key)
  // A package's schema.haus as the entry is that package (core §13.3, packages.identity.entry-package): its manifest
  // read and checked, the package's ids, among the schema's packages as one given by its directory (a package given
  // with its name is the same or a second one, `duplicate-package`; one in a folder is replaced), no files imported.
  if (basename(key) === PACKAGE_SCHEMA && (yield* has(r, entryDir, MANIFEST))) {
    const pkg = yield* packageIn(r, entryDir, shown(r, entryDir), "directory")
    texts.set(entry, pkg.schema)
    packages.push(pkg)
  } else {
    texts.set(entry, yield* schemaFileText(r, key))
  }
  const id = packages.length === 0 ? undefined : `${packages[0]!.name}@${packages[0]!.version.split(".")[0]}`
  // Every relative import, breadth first, from the real path of the file that imports it (none for a package).
  const queue: string[] = id === undefined ? [key] : []
  const seen = new Set<string>([key])
  // The files opened, the ones that couldn't be read included.
  const opened = new Set<string>([key])
  while (queue.length > 0) {
    const from = queue.shift()!
    const fromKey = fromRoot(root, from)
    let imports: readonly string[]
    try {
      imports = schemaOutline(texts.get(fromKey)!).imports.map((i) => i.module).filter((m) => m.startsWith("./") || m.startsWith("../"))
    } catch {
      continue // a syntax error: the compile reports it
    }
    for (const module of imports) {
      try {
        const up = upCount(module)
        const start = resolve(dirname(from), ...Array<string>(up).fill(".."))
        const names = (module + EXTENSION).replace(/^\.\//, "").split("/").slice(up)
        // The path the import resolves to from the root, for messages (core §13.3, packages.root.import-in-messages).
        const path = shown(r, join(start, ...names))
        // Counted in names: above a root that is the file system's (`Files.fromMap`), `..` is the root again.
        const depth = fromKey.split("/").length - 1
        if (up > depth) throw new ModuleError("import-outside-root", `${path} is above the build's root (the entry file's directory, or the root option)`)
        const target = yield* walkDown(r, start, names, path)
        // An application's file doesn't reach into a package: it imports the package by name.
        for (const d of ancestors(dirname(target))) {
          if (!inside(root, d)) break
          const listed = yield* list(r, d)
          if (listed === undefined) throw new Error(`whether ${shown(r, d)} is a package's directory can't be checked (it can't be listed), so ${path} is not read`)
          if (listed.has(MANIFEST)) throw new ModuleError("package-path", `${path} is in the package directory ${shown(r, d)}: import the package by its name`)
        }
        if (seen.has(target)) continue
        if (!opened.has(target) && opened.size >= MAX_FILES) throw new ModuleError("too-many-files", `more than ${MAX_FILES} schema files are imported`)
        opened.add(target)
        texts.set(fromRoot(root, target), yield* schemaFileText(r, target))
        seen.add(target)
        queue.push(target)
      } catch (e) {
        if (!(e instanceof Error) || e instanceof TypeError || e instanceof RangeError) throw e
        // The build ends here: nothing after this import is read.
        if (e instanceof BuildTooLargeError) throw new HausPackageError(`can't import ${quoteText(module)} of ${quotePath(fromKey)}: ${e.message}`, e.code)
        failures.set(`${fromKey}\0${module}`, { code: e instanceof ModuleError ? e.code : undefined, message: e.message })
      }
    }
  }
  // Packages given by their directory, and folders of packages (packages.md §2), relative to the working directory.
  for (const p of options.packages ?? []) {
    const dir = yield* givenDirectory(r, cwd, p, "package directory")
    if (!(yield* has(r, dir, MANIFEST))) throw new ModuleError("import-not-found", `${shown(r, dir)} is not a schema package: it has no ${MANIFEST}`)
    packages.push(yield* packageIn(r, dir, shown(r, dir), "directory"))
  }
  const folders: Folder[] = []
  for (const f of options.folders ?? []) folders.push(yield* folderIn(r, yield* givenDirectory(r, cwd, f, "folder of packages")))
  return sourcesFrom({ entry, files: texts, id, failures, packages, folders })
}

/** The walk reading a schema: the entry file at `path` (relative to `cwd`), its relative imports, the packages and folders given. */
export const sourcesWalk = (path: string, cwd: string, options: ReadSourcesOptions = {}): Walk<Sources> => walking(() => sourcesAt(path, cwd, options))

/**
 * Read a schema (core §13.3, packages.md §2): the entry file at `path`, the
 * files it imports relatively (each once, inside the build's root, following
 * no link), and the packages and folders of packages given, through `files`.
 * Gives `Sources` for `Schema.compile`. A relative import that can't be read
 * is kept and reported at the import when compiling; the entry file, a root
 * that doesn't contain it, and a package or folder given that can't be read
 * fail here, and so does a schema whose files have more than 16 MiB together
 * or whose directories list more than 1,048,576 names (`too-many-files`).
 */
export const readSources = (path: string, files: Files, options: ReadSourcesOptions = {}): Promise<Result<Sources, HausError>> => runAsync(sourcesWalk(path, cwdOf(files), options), files)

/** `readSources` on file access that answers at once: for tools that must answer at once (a TypeScript content mapper, a Node loader hook). */
export const readSourcesSync = (path: string, files: FilesSync, options: ReadSourcesOptions = {}): Result<Sources, HausError> => runSync(sourcesWalk(path, cwdOf(files), options), files)
