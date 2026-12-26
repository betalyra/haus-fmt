/**
 * Schemas from schema files, with packages and the rules of both (spec
 * §13–§15, packages.md, rules.md), as Effect schemas:
 *
 *   const program = Effect.gen(function* () {
 *     const sources = yield* Haus.readSources("order.schema.haus")           // needs FileSystem
 *     const { schemas } = yield* Haus.compile(Haus.Sources.withPackage(sources, acme))
 *     return yield* Haus.decode(schemas.Order!)(text)
 *   }).pipe(Effect.provide(NodeFileSystem.layer))                           // @effect/platform-node
 *
 * Reading is the only step that touches files: an Effect that needs Effect's
 * `FileSystem`. Compiling reads nothing: `Haus.compile` takes
 * `Sources` (read, or made from plain data with `Haus.Sources.make`) and needs
 * no service. Everything haus decides comes from `@haus-fmt/haus`: the
 * schema files, the standard modules and the official packages built in, the
 * packages given, and the rules in all of them. This module turns the
 * compiled schema into Effect schemas. Each rule runs on `@haus-fmt/haus`'s
 * decoding of its type's value, without codecs, before Effect builds its
 * types.
 */
import {
  Package as CorePackage, Result, Schema as CoreSchema, Sources as CoreSources, type Folder, type Package as PackageValue, type Schema as CompiledCore,
  type Sources as SourcesValue, type CodecWarning, type SchemaWarning,
  folderWalk, packageWalk, sourcesWalk,
} from "@haus-fmt/haus/internal"
import { Effect, type FileSystem } from "effect"
import { compileErrorOf, HausCompileError, HausConfigError } from "./errors.js"
import { runWalk, workingDirectory } from "./read.js"
import { fromSchemaFile, type CompiledSchemaFile, type RuleCheck } from "./schema-file.js"

// ── errors ───────────────────────────────────────────────────

/** A core Result as an Effect: its failure (a core error) as this package's. */
const fromCore = <A>(r: Result<A, Parameters<typeof compileErrorOf>[0]>): Effect.Effect<A, HausCompileError | HausConfigError> =>
  r._tag === "Success" ? Effect.succeed(r.success) : Effect.fail(compileErrorOf(r.failure))

/** `fromCore` for steps that can only fail with a compile error (never a configuration mistake). */
const compiling = <A>(r: Result<A, Parameters<typeof compileErrorOf>[0]>): Effect.Effect<A, HausCompileError> =>
  Effect.catchTag(fromCore(r), "HausConfigError", (e) => Effect.die(e))

// ── Sources ──────────────────────────────────────────────────

/**
 * Sources (packages.md §2), as `@haus-fmt/haus` has them:
 *
 * - `Haus.Sources.make(entry, files)`: from plain data (a file, a database,
 *   memory), with the checks of reading except the file system's: each path
 *   relative, without `.` or `..`, at most 256 files of at most 1 MiB, the
 *   entry among them. Fails with a HausCompileError.
 * - `Haus.Sources.withPackage(sources, pkg)` (or `withPackage(pkg)(sources)`):
 *   give a compile a package as a value.
 */
export const Sources = Object.freeze({
  make: (entry: string, files: Readonly<Record<string, string>> | ReadonlyMap<string, string>, options: { readonly id?: string } = {}): Effect.Effect<SourcesValue, HausCompileError> =>
    compiling(CoreSources.make(entry, files, options)),
  withPackage: CoreSources.withPackage,
  is: CoreSources.is,
})

export type { Folder, PackageValue as PackageType, SourcesValue as SourcesType }

// ── Package ──────────────────────────────────────────────────

/** What `Haus.Package.make` takes: a package as plain data, its rules in its schema. */
export interface PackageData {
  /** The manifest's text (`package.haus`). */
  readonly manifest: string
  /** The schema's text (`schema.haus`), its rules included. */
  readonly schema: string
  /** The packages its schema imports, for a library's bundle (packages.md §3). */
  readonly dependencies?: readonly PackageValue[]
}

/**
 * Package values (packages.md §3), as `@haus-fmt/haus` has them:
 * `Haus.Package.make({ manifest, schema, dependencies? })`, a package from
 * plain data, checked as a directory's would be except for files. A bad
 * manifest is a HausCompileError.
 */
export const Package = Object.freeze({
  make: (data: PackageData): Effect.Effect<PackageValue, HausCompileError> =>
    compiling(CorePackage.make({
      manifest: data.manifest,
      schema: data.schema,
      ...(data.dependencies === undefined ? {} : { dependencies: data.dependencies }),
    })),
  is: CorePackage.is,
})

// ── reading ──────────────────────────────────────────────────

/** Options of reading a schema (core §13.3, packages.md §2). */
export interface ReadSourcesOptions {
  /** The build's root, relative to the entry file's directory: relative imports can't go above it. Default: the entry file's directory. */
  readonly root?: string
  /** Package directories given explicitly, relative to the working directory. */
  readonly packages?: readonly string[]
  /** Folders of packages, relative to the working directory: each subdirectory with a `package.haus` is a package. */
  readonly folders?: readonly string[]
}

/*
 * Reading schema files and packages (packages.md §2) is the one step of the
 * package layer that touches files: an Effect that needs Effect's
 * `FileSystem` (provide `NodeFileSystem.layer` from `@effect/platform-node`,
 * Bun's, or your own). The read is `@haus-fmt/haus`'s, with the file rules
 * of core §13.3, answered by `FileSystem` (`./read.ts`). Sources from
 * anywhere else: `Haus.Sources.make`, or `Sources.read` of `@haus-fmt/haus`
 * with a `Files` (`Files.fromMap`, over `fetch`).
 */

/** Read a schema: the entry file, its relative imports, the packages and folders of packages given (core §13.3, packages.md §2). Relative paths are from the working directory. */
export const readSources = Effect.fn("Haus.readSources")(function* (path: string, options: ReadSourcesOptions = {}): Effect.fn.Return<SourcesValue, HausCompileError, FileSystem.FileSystem> {
  return yield* compiling(yield* runWalk(sourcesWalk(path, yield* workingDirectory, options)))
})

/** Read the schema package in the directory `dir`: a package value, its rules in its schema. */
export const readPackage = Effect.fn("Haus.readPackage")(function* (dir: string): Effect.fn.Return<PackageValue, HausCompileError, FileSystem.FileSystem> {
  return yield* compiling(yield* runWalk(packageWalk(dir, yield* workingDirectory)))
})

/** Read a folder of packages: its packages, and the subdirectories skipped. */
export const readPackages = Effect.fn("Haus.readPackages")(function* (folder: string): Effect.fn.Return<Folder, HausCompileError, FileSystem.FileSystem> {
  return yield* compiling(yield* runWalk(folderWalk(folder, yield* workingDirectory)))
})

// ── compiling ────────────────────────────────────────────────

/** A compiled schema: the Effect schemas of the entry file's types, with the core's compiled schema they come from. */
export interface CompiledSchema extends CompiledSchemaFile {
  /** The schema `@haus-fmt/haus` compiled: its file, packages and rules. */
  readonly compiled: CompiledCore
  /** The packages the schema reaches, by name: the official ones built in too. */
  readonly packages: ReadonlyMap<string, PackageValue>
  /** The schema file's warnings (`deprecated`, `unknown-attribute`, `no-json-form`). */
  readonly warnings: readonly (SchemaWarning | CodecWarning)[]
}

/**
 * The rules of a compiled schema, by type id, as `@haus-fmt/haus` runs them
 * (the rules of its schema files, its packages' and standard modules'
 * included): on its decoding of the haus value, without codecs
 * (spec/rules.md §2.3), so a rule sees the same value in both libraries.
 * Built when first run.
 */
const ruleChecks = (schema: CompiledCore): ReadonlyMap<string, RuleCheck> =>
  new Map([...schema.instances].flatMap(([id, inst]) => {
    if (inst.definition.rule === undefined) return []
    let check: RuleCheck["check"] | undefined
    const run: RuleCheck["check"] = (value, session) => (check ??= schema.engine().ruleOf(inst) ?? (() => undefined))(value, session)
    return [[id, { type: id, check: run }] as const]
  }))

/**
 * The Effect schemas of a schema `@haus-fmt/haus` compiled
 * (`Schema.compile`): each type of its entry file, every rule a check of its
 * type, before any codec (rules.md §2.3, packages.md §6).
 */
export const fromSchema = (schema: CompiledCore): CompiledSchema => ({
  ...fromSchemaFile(schema.file, { rules: ruleChecks(schema) }),
  compiled: schema,
  packages: schema.packages,
  warnings: schema.warnings,
})

/**
 * Compile sources (spec §14, packages.md §7): the entry file and the files
 * it imports, the standard modules and official packages (built in) and the
 * packages given, the rules of every file; then the Effect schemas of its
 * types. Fails with a HausCompileError: a schema file's error at its place
 * (a rule that doesn't load), `duplicate-package`, `package-manifest`.
 * Reads nothing: it needs no service.
 */
export const compile = (sources: SourcesValue): Effect.Effect<CompiledSchema, HausCompileError> =>
  Effect.suspend(() => compiling(CoreSchema.compile(sources))).pipe(Effect.map(fromSchema), Effect.withSpan("Haus.compile"))
