/**
 * Schemas from schema files, with packages, rules and codecs (spec §13–§15,
 * packages.md): read, compile, decode, encode.
 *
 *   const schema = pipe(
 *     await Sources.read("order.schema.haus", nodeFiles),      // nodeFiles from @haus-fmt/haus/node; or Sources.make(…) from data
 *     Result.map(Sources.withPackage(acme)),
 *     Result.flatMap(Schema.compile),
 *     Result.flatMap(Schema.withCodec(instantAsDate)),
 *   )
 *   const order = Result.flatMap(schema, (s) => Schema.decode(s, Order)(text))   // Result<Order, HausError>
 *
 * Reading is the only step that touches files, through the file access it
 * is given (`Files`); `Sources.make` and `Package.make` take plain data, so a
 * compile can run with no file system.
 * A compile has the official packages built in, the packages the sources
 * carry (values and directories read), and nothing else: it never looks for
 * a package (packages.md §2). The rules written in the schema files, the
 * packages' and the standard modules' included, in the rule language
 * (spec/rules.md), are loaded with them and always checked: on every value of
 * their type that is decoded or encoded, before any codec.
 *
 * Every function that can fail gives a Result; none throws (a value changed
 * after it was built is a programming error, `value-changed`).
 */
import { quotePath, quoteText } from "./chars.js"
import { HausConfigError, HausPackageError, isHausError, isPlainHausError, isValueDecodeError, placed, type ErrorCode, type HausError } from "./errors.js"
import { wholeOptionIssue, type FormatOptions } from "./format.js"
import { OFFICIAL } from "./official.js"
import { checkSchemaText, Package, rulesFieldProblem, sameTexts, shownPackage, utf8Length } from "./package.js"
import { withDefaults } from "./parser.js"
import { placeInText } from "./places.js"
import { wholeItems } from "./stream.js"
import { BUILT_IN_TYPE_IDS, type CodecWarning } from "./codec-ids.js"
import { attempt, Result } from "./result.js"
import * as h from "./schema.js"
import { fromSchemaFile, schemaDeclarations, type CompiledSchemaFile, type DeclarationOptions } from "./schema-compile.js"
import { BuildTooLargeError, MAX_BUILD_BYTES, ModuleError, parseSchemaFile, PRELUDE_ARITY, type Definition, type Instance, type ModuleResolver, type ParseSchemaOptions, type ResolvedModule, type SchemaFile, type SchemaWarning, type Type as SchemaType } from "./schema-file.js"
import { checkEntryNames, readSources, readSourcesSync, type ReadSourcesOptions } from "./read.js"
import type { FilesSync } from "./files.js"
import type { StandardSchemaV1 } from "./standard.js"
import { Type, type StreamType, type TypeLambda, type TypeOf } from "./types.js"
import { isValue, type Value } from "./value.js"

// ── Sources ──────────────────────────────────────────────────

/** Why reading a relative import failed (`Sources.read`), replayed at the import when compiling. */
export interface ReadFailure {
  readonly code: ErrorCode | undefined
  readonly message: string
}

/** The packages read from a folder (packages.md §2): those it has, and its subdirectories skipped, named. */
export interface Folder {
  readonly path: string
  readonly packages: readonly Package[]
  readonly skipped: readonly string[]
  /** Those with a manifest whose `schema.haus` can't be read, by name: an error where an import reaches one. */
  readonly unreadable?: ReadonlyMap<string, ReadFailure>
}

/**
 * What a compile reads, as data: the schema's files (the entry file and the
 * files it imports relatively, by their paths from the build's root, spec
 * §13.3) and the packages given to it. Make one with `Sources.read` (through
 * a `Files`: `nodeFiles` from `@haus-fmt/haus/node`, `Files.fromMap`) or
 * `Sources.make` (from plain data).
 */
export interface Sources {
  readonly _tag: "Sources"
  /** The entry file's path among `files`: `order.schema.haus`, `app/order.schema.haus`. */
  readonly entry: string
  /** The schema files by their paths from the build's root, `/`-separated. */
  readonly files: ReadonlyMap<string, string>
  /**
   * The entry file's id (spec §13.3, "Identity"), when it isn't its path: a
   * package's `schema.haus` is `@org/name@N`, and `Sources.read` gives the
   * package among `packages` (packages.identity.entry-package).
   */
  readonly id: string | undefined
  /** Relative imports that reading refused (`from \0 module`), reported at the import when compiling. */
  readonly failures: ReadonlyMap<string, ReadFailure>
  /** Packages given: values (`withPackage`) and directories read (`Sources.read`'s `packages`). */
  readonly packages: readonly Package[]
  /** Folders of packages read (`Sources.read`'s `folders`): their packages don't replace a package given. */
  readonly folders: readonly Folder[]
}

const MAX_FILES = 256
/** A path among a sources' files: names separated by `/`, none empty, `.` or `..`. */
const SOURCE_PATH = /^(?!\/)(?:(?!\.\.?(?:\/|$))[^/\0]+\/)*(?!\.\.?$)[^/\0]+$/

const isSources = (u: unknown): u is Sources => typeof u === "object" && u !== null && (u as { _tag?: unknown })._tag === "Sources"

/** @internal Sources from checked parts, for the readers. */
export const sourcesOf = (parts: Omit<Sources, "_tag">): Sources => Object.freeze({ _tag: "Sources", ...parts })

/**
 * Sources from plain data (packages.md §2: a program may have its files from
 * anywhere): the entry file's path and the files by path, from the build's
 * root. The checks of reading files, except those about the file system:
 * each path a plain relative path (`order.schema.haus`, `shared/address.schema.haus`),
 * at most 256 files of at most 1 MiB each, UTF-8 text.
 *
 *   Sources.make("order.schema.haus", { "order.schema.haus": text, "common.schema.haus": common })
 */
const make = (entry: string, files: Readonly<Record<string, string>> | ReadonlyMap<string, string>, options: { readonly id?: string } = {}): Result<Sources, HausPackageError> =>
  attempt(() => {
    const all = new Map(files instanceof Map ? files : Object.entries(files as Readonly<Record<string, string>>))
    if (all.size > MAX_FILES) throw new HausPackageError(`more than ${MAX_FILES} schema files`, "too-many-files")
    for (const [path, text] of all) {
      if (typeof path !== "string" || !SOURCE_PATH.test(path)) throw new HausPackageError(`${quoteText(String(path))} is not a path from the build's root: names separated by /, without . or ..`, "import-not-found")
      if (typeof text !== "string") throw new HausPackageError(`${quoteText(path)} must be the file's text`, "import-not-found")
      checkSchemaText(text, quoteText(path))
    }
    if (!all.has(entry)) throw new HausPackageError(`the entry file ${quoteText(entry)} is not among the files given`, "import-not-found")
    checkEntryNames(entry)
    return sourcesOf({ entry, files: all, id: options.id, failures: new Map(), packages: [], folders: [] })
  }, (e): e is HausPackageError => e instanceof HausPackageError)

/** The package given to `withPackage`, else a TypeError: anything else (Package.make's Result, say) is a misuse of the API. */
const givenPackage = (pkg: unknown): Package => {
  if (Package.is(pkg)) return pkg
  const tag = typeof pkg === "object" && pkg !== null ? (pkg as { _tag?: unknown })._tag : undefined
  const what = tag === "Success" || tag === "Failure" ? "a Result (take the Package out of Package.make's Result first)" : `not a Package (${pkg === null ? "null" : typeof pkg})`
  throw new TypeError(`Sources.withPackage: the package given is ${what}`)
}

/** Sources with one more package given. Throws a TypeError when `pkg` is not a Package (a programming error). */
const withPackage: {
  (pkg: Package): (sources: Sources) => Sources
  (sources: Sources, pkg: Package): Sources
} = ((...args: [Sources, Package] | [Package]) => {
  const pkg = givenPackage(args.length === 2 ? args[1] : args[0])
  return args.length === 2 ? sourcesOf({ ...args[0], packages: [...args[0].packages, pkg] }) : (s: Sources) => sourcesOf({ ...s, packages: [...s.packages, pkg] })
}) as never

/**
 * Sources: `Sources.read(path, files)` reads a schema through file access
 * (`nodeFiles`, `Files.fromMap`, your own over `fetch`), `Sources.readSync`
 * through file access that answers at once, `Sources.make(entry, files)`
 * takes plain data, and `Sources.withPackage(pkg)` gives a compile a package
 * as a value (a library's bundle, `Package.make(…)`).
 */
export const Sources = Object.freeze({ read: readSources, readSync: readSourcesSync, make, withPackage, is: isSources })

// ── Codecs ───────────────────────────────────────────────────

/**
 * A codec (spec §13.4): the host type of the named type `Id`, as a typed
 * pair of functions between the value the type's schema decodes (`A`, the
 * type without codecs) and the program's host value (`B`). It runs after the
 * type's schema and rule, so it can reject more values, never fewer: a
 * failure of `decode` is `codec-rejected` (HausCodecRejectedError), with the
 * type's id and the failure (`E`, the program's own error) as its `cause`;
 * `encode` rejects what it can't write (`cannot-encode`). Decoding what it
 * encoded must give the same value.
 */
export interface Codec<Id extends string = string, A = never, B = unknown, E = unknown> {
  readonly _tag: "Codec"
  readonly id: Id
  readonly decode: (a: A) => Result<B, E>
  readonly encode: (b: B) => Result<A, unknown>
}

/**
 * `Codec.make(type, { decode, encode })`: a codec for a type, by its handle.
 * `decode` receives the value the type's schema decoded; a part with a codec
 * of its own is its host value there (spec §13.4, inside out). What `decode`
 * fails with (`E`: a string, an Error, a value of the program's) comes back
 * as the `cause` of the `codec-rejected` error, typed: `Schema.decode` with
 * the codec fails with `HausCodecRejectedError<E>`.
 *
 *   class UnsupportedCurrency extends Error {}
 *   const shopCurrency = Codec.make(Money.Currency, {
 *     decode: (c) => (SHOP.has(c) ? Result.succeed(c) : Result.fail(new UnsupportedCurrency(`${c} is not sold here`))),
 *     encode: Result.succeed,
 *   })
 */
const makeCodec = <F extends TypeLambda, Id extends string, B, E = never>(
  type: Type<F, Id>,
  pair: { readonly decode: (a: TypeOf<F, {}>) => Result<B, E>; readonly encode: (b: B) => Result<TypeOf<F, {}>, unknown> },
): Codec<Id, TypeOf<F, {}>, B, E> => Object.freeze({ _tag: "Codec", id: type.id, decode: pair.decode, encode: pair.encode })

export const Codec = Object.freeze({ make: makeCodec })

/** A codec as the engine applies it: a transform whose failures are thrown, so that the engine reports them at the type's place, with their cause. */
const engineCodec = (c: Codec<string, unknown, unknown, unknown>) => ({
  id: c.id,
  apply: (base: h.AnySchema) =>
    h.transform(
      base,
      (a: unknown) => {
        const r = c.decode(a)
        if (r._tag === "Failure") throw new h.CodecFailure(r.failure)
        return r.success
      },
      (b: unknown) => {
        const r = c.encode(b)
        if (r._tag === "Failure") throw new h.CodecFailure(r.failure)
        return r.success
      },
      { type: c.id },
    ),
})

// ── Schema ───────────────────────────────────────────────────

/**
 * A compiled schema: the entry file's types, the packages it reaches (their
 * rules, like every file's, on its definitions), and the codecs set. `H` (type-level only) holds the host
 * types the codecs choose, by type id; `E` the errors their `decode`s fail
 * with, which decoding gives back as `HausCodecRejectedError<E>`.
 */
export interface Schema<H = {}, E = never> {
  readonly _tag: "Schema"
  /** The schema file, checked (its definitions, imports and warnings). */
  readonly file: SchemaFile
  /**
   * The handles of the entry file's named types by name, its own and those it
   * imports: `schema.types.Order` decodes, takes a codec (`Codec.make`), and
   * has the type's id (`schema.types.Order.id`, `./order#Order`, spec §13.3),
   * so no id is written by hand. Stream types are in `streams`.
   */
  readonly types: Readonly<Record<string, Type>>
  /** The handles of the entry file's stream types by name (`type Log = Stream Entry`): `schema.streams.Log`. */
  readonly streams: Readonly<Record<string, StreamType>>
  /** The packages the schema reaches, by name, with the version used: built-in ones too. */
  readonly packages: ReadonlyMap<string, Package>
  /** Warnings: the entry file's own (`deprecated`, `unknown-attribute`, `no-json-form`, …) and `unused-codec`. Those of every file: `file.files`. */
  readonly warnings: readonly (SchemaWarning | CodecWarning)[]
  /** Type-level only: the codecs' host types. */
  readonly "~hosts"?: H
  /** Type-level only: the errors the codecs' `decode`s fail with. */
  readonly "~errors"?: E
  /** @internal The codecs set, by type id. */
  readonly codecs: ReadonlyMap<string, Codec<string, unknown, unknown, unknown>>
  /** @internal Every named type the schema reaches, by id: zero-argument instances, and the definitions of the others. */
  readonly instances: ReadonlyMap<string, Instance>
  readonly definitions: ReadonlyMap<string, Definition>
  /** @internal The schemas of the engine, built once per Schema. */
  readonly engine: () => CompiledSchemaFile
}

const isSchema = (u: unknown): u is Schema<unknown, unknown> => typeof u === "object" && u !== null && (u as { _tag?: unknown })._tag === "Schema"

/**
 * A file's id, from its path from the root: `./` and the path without the extension (spec §13.3, "Identity",
 * packages.identity.file-prefix), so never a package's (`@org/name@N`), a standard module's (`std/uuid`) or the
 * prelude's id: `./std/uuid#Uuid` for `std/uuid.schema.haus`, and a codec for `std/uuid#Uuid` never runs on it.
 */
const fileIdOf = (path: string): string => `./${path.replace(/\.schema\.haus$/, "")}`

/** The packages of a compile, by name, the subdirectories of folders skipped (packages.md §2, §3), and the count of its texts. */
interface Collected {
  readonly byName: ReadonlyMap<string, Package>
  readonly skipped: readonly string[]
  /** The packages of folders whose `schema.haus` can't be read, by name; also one that would be compared with another of its name. */
  readonly unreadable: ReadonlyMap<string, ReadFailure>
  readonly count: (key: string | Package, ...texts: readonly string[]) => void
}

/**
 * Counts the texts of a build, those of each key once: a file by its path,
 * a package by its value. More than `MAX_BUILD_BYTES` together is
 * `too-many-files` (spec §13.3).
 */
const textCounter = (): Collected["count"] => {
  let left = MAX_BUILD_BYTES
  const counted = new Set<string | Package>()
  return (key, ...texts) => {
    if (counted.has(key)) return
    counted.add(key)
    for (const text of texts) left -= utf8Length(text)
    if (left < 0) throw new BuildTooLargeError("bytes")
  }
}

/**
 * The packages a compile has: the official ones (built in), the packages
 * given (values, their bundles' dependencies, directories), and those found
 * in folders, which replace none. A copy of an official package must be the
 * built-in one byte for byte, and two different packages with one name are
 * `duplicate-package`: both checked when the compile starts, whether a
 * schema imports the name or not (packages.md §3, packages.duplicates.eager).
 * The entry file and every package given count among the build's texts, the
 * other files when an import reaches them.
 */
const collect = (sources: Sources): Collected => {
  const count = textCounter()
  try {
    const entry = sources.files.get(sources.entry)!
    // An entry file that is a package's schema is among the packages.
    if (!sources.packages.some((p) => p.schema === entry)) count(sources.entry, entry)
    const counted = new Set<Package>()
    const countAll = (packages: readonly Package[]): void => {
      for (const p of packages) {
        if (counted.has(p)) continue
        counted.add(p)
        if (p !== OFFICIAL.get(p.name)) count(p, p.manifest, p.schema)
        countAll(p.dependencies)
      }
    }
    countAll(sources.packages)
    for (const folder of sources.folders) countAll(folder.packages)
  } catch (e) {
    throw e instanceof BuildTooLargeError ? new HausPackageError(e.message, e.code) : e
  }
  const byName = new Map<string, Package>(OFFICIAL)
  const fromDirectory = new Set<string>()
  const official = (p: Package): boolean => {
    const builtIn = OFFICIAL.get(p.name)
    if (builtIn === undefined) return false
    if (!sameTexts(builtIn, p)) {
      throw new HausPackageError(`${p.name} is an official package, built in at ${quoteText(builtIn.version)}; the copy given (${shownPackage(p)}) differs from it: an official package can't be replaced`, "duplicate-package")
    }
    return true
  }
  // Copies with the same files are one package: the first is kept.
  const add = (p: Package): void => {
    if (official(p)) return
    const first = byName.get(p.name)
    if (first === undefined) byName.set(p.name, p)
    else same(first, p)
  }
  const same = (first: Package, p: Package): void => {
    if (!sameTexts(first, p)) throw new HausPackageError(`two packages are named ${p.name}: ${shownPackage(first)} and ${shownPackage(p)}`, "duplicate-package")
  }
  // Given packages, with the dependencies of bundles (each once).
  const seen = new Set<Package>()
  const given = (p: Package): void => {
    if (seen.has(p)) return
    seen.add(p)
    add(p)
    if (p.origin.kind === "directory") fromDirectory.add(p.name)
    p.dependencies.forEach(given)
  }
  sources.packages.forEach(given)
  // Folders: a package given by its directory (the entry file's package too) is used instead; any other with its
  // name and other files is a second package. The entry file isn't one of the packages given: copies that only it
  // replaces are compared all the same.
  const own = entryPackageOf(sources, byName)
  const byOwn = own !== undefined && sources.packages.filter((p) => p.name === own.name).length === 1
  let replaced: Package | undefined
  const skipped: string[] = []
  const unreadable = new Map<string, ReadFailure>()
  for (const folder of sources.folders) {
    skipped.push(...folder.skipped)
    for (const [name, failure] of folder.unreadable ?? []) if (!fromDirectory.has(name) && !unreadable.has(name)) unreadable.set(name, failure)
    for (const p of folder.packages) {
      if (official(p)) continue
      if (byOwn && p.name === own.name) same((replaced ??= p), p)
      if (fromDirectory.has(p.name)) continue
      add(p)
    }
  }
  return { byName, skipped, unreadable, count }
}

/** The id of a package's schema: `@org/name@N`. */
const packageId = (p: Package): string => `${p.name}@${p.version.split(".")[0]}`

/**
 * The package whose `schema.haus` is the entry file (`Sources.read` gives its
 * id, `@org/name@N`, and the package among those given; core §13.3,
 * packages.identity.entry-package), or undefined.
 */
const entryPackageOf = (sources: Sources, byName: ReadonlyMap<string, Package>): Package | undefined => {
  const name = sources.id === undefined ? undefined : /^(@[^@]+)@[0-9]+$/.exec(sources.id)?.[1]
  const p = name === undefined ? undefined : byName.get(name)
  return p !== undefined && packageId(p) === sources.id && p.schema === sources.files.get(sources.entry) ? p : undefined
}

/**
 * How the entry file is parsed: its key for the resolver and its id. A
 * package's schema is keyed as a package (it imports no files) and is one of
 * the packages reached; any other entry has the id of its path (`./order`).
 */
const entryOf = (sources: Sources, collected: Collected, reached: Map<string, Package>): { readonly key: string; readonly id: string } => {
  const p = entryPackageOf(sources, collected.byName)
  if (p === undefined) return { key: sources.entry, id: sources.id ?? fileIdOf(sources.entry) }
  const problem = rulesFieldProblem(p)
  if (problem !== undefined) throw new HausPackageError(problem, "package-manifest")
  reached.set(p.name, p)
  return { key: `pkg:${p.name}`, id: packageId(p) }
}

/** The resolver of a compile: relative files from the sources, packages by name from `collected`. Records the packages reached. */
const resolverOf = (sources: Sources, collected: Collected, reached: Map<string, Package>): ModuleResolver => ({
  resolve(module: string, from: string | undefined): ResolvedModule {
    if (module.startsWith("./") || module.startsWith("../")) {
      if (from?.startsWith("pkg:")) throw new ModuleError("package-path", `the schema of ${from.slice(4)} can't import files, only packages by name`)
      const origin = from ?? sources.entry
      const failure = sources.failures.get(`${origin}\0${module}`)
      if (failure !== undefined) throw failure.code === undefined ? new Error(failure.message) : new ModuleError(failure.code, failure.message)
      const dir = origin.split("/").slice(0, -1)
      const names = module.split("/")
      let up = 0
      while (names[up] === "..") up++
      if (up > dir.length) {
        const above = [...Array<string>(up - dir.length).fill(".."), ...names.slice(up)].join("/")
        throw new ModuleError("import-outside-root", `${quotePath(above)}.schema.haus is above the build's root`)
      }
      const path = [...dir.slice(0, dir.length - up), ...names.slice(names[0] === "." ? 1 : up)].join("/") + ".schema.haus"
      const text = sources.files.get(path)
      if (text === undefined) throw new Error(`file not found: ${quotePath(path)}`)
      collected.count(path, text)
      return { key: path, id: fileIdOf(path), text, path }
    }
    const unread = collected.unreadable.get(module)
    if (unread !== undefined) throw new ModuleError(unread.code ?? "import-not-found", unread.message)
    const p = collected.byName.get(module)
    if (p === undefined) {
      const skipped = collected.skipped.length === 0 ? "" : `; these packages could not be read: ${collected.skipped.join(", ")}`
      throw new Error(`package not found: ${quoteText(module)} is not among the packages given (give it as a value with Sources.withPackage, or its directory to Sources.read)${skipped}`)
    }
    const problem = rulesFieldProblem(p)
    if (problem !== undefined) throw new ModuleError("package-manifest", problem)
    reached.set(p.name, p)
    return { key: `pkg:${p.name}`, id: packageId(p), text: p.schema, version: p.version, package: p.name, manifest: p.manifest, path: p.name }
  },
})

/**
 * The named types the schema reaches (packages.md §7): every instance its
 * file's definitions name, directly or through other types, in any package.
 * Zero-argument instances by id, and every definition met by id.
 */
const reach = (file: SchemaFile): { readonly instances: Map<string, Instance>; readonly definitions: Map<string, Definition> } => {
  const instances = new Map<string, Instance>()
  const definitions = new Map<string, Definition>()
  const seenInstances = new Set<Instance>()
  const seenTypes = new Set<SchemaType>()
  // The arguments of a case: its copies share them.
  const seenLists = new Set<readonly SchemaType[]>()
  // An explicit stack: types nest as deep as schema files allow, and instances form cycles.
  const stack: SchemaType[] = []
  // A generic type is looked at once, as it is written, and the arguments of each use apart: it names no other types
  // with other arguments, and two uses in each of n generic types would make 2ⁿ instances.
  const visit = (used: Instance): void => {
    stack.push(...used.args)
    const inst = used.args.length > 0 ? used.definition.template : used
    if (seenInstances.has(inst)) return
    seenInstances.add(inst)
    definitions.set(inst.definition.id, inst.definition)
    if (inst.args.length === 0 && !instances.has(inst.definition.id)) instances.set(inst.definition.id, inst)
    stack.push(inst.body)
  }
  file.definitions.forEach((d) => visit(d.template))
  while (stack.length > 0) {
    const t = stack.pop()!
    if (seenTypes.has(t)) continue
    seenTypes.add(t)
    switch (t.kind) {
      case "ref":
        visit(t.instance)
        break
      case "array":
      case "maybe":
      case "secret":
        stack.push(t.item)
        break
      case "map":
        stack.push(t.value)
        break
      case "record":
        for (const f of t.fields) stack.push(f.type)
        break
      case "variant":
        for (const c of t.cases) {
          if (c.payload.kind === "record") stack.push(c.payload.named ?? c.payload.record)
          else if (c.payload.kind === "positional" && !seenLists.has(c.payload.items)) {
            seenLists.add(c.payload.items)
            for (const item of c.payload.items) stack.push(item)
          }
        }
        break
      default:
        break
    }
  }
  return { instances, definitions }
}

/** The handles of the entry file's named types by name (its own and those it imported), types and streams apart, in objects without a prototype. */
const handlesOf = (file: SchemaFile): Pick<Schema, "types" | "streams"> => {
  const types = Object.create(null) as Record<string, Type>
  const streams = Object.create(null) as Record<string, StreamType>
  for (const [name, d] of [...file.imported, ...file.definitions.map((d) => [d.name, d] as const)]) {
    if (d.template.stream) streams[name] = Type.stream(d.id)
    else types[name] = Type.make(d.id)
  }
  return { types: Object.freeze(types), streams: Object.freeze(streams) }
}

/** The Schema of `file` with `codecs`; its engine is built when first used. */
const schemaOf = <H, E>(parts: Omit<Schema<H, E>, "_tag" | "engine" | "~hosts" | "~errors">): Schema<H, E> => {
  let engine: CompiledSchemaFile | undefined
  return Object.freeze({
    _tag: "Schema",
    ...parts,
    engine: () => (engine ??= fromSchemaFile(parts.file, { codecs: [...parts.codecs.values()].map(engineCodec) })),
  })
}

/**
 * Compile sources (spec §14, packages.md §7): the entry file and the files
 * it imports, the official packages and the packages given, each file's
 * rules loaded with it. Fails with the schema file's errors
 * (HausSchemaFileError, at their place: a rule that doesn't load, a package
 * whose manifest has the field `rules` at the import that reaches it), the
 * package layer's (HausPackageError: `duplicate-package`,
 * `package-manifest`), never with an exception.
 */
const compile = (sources: Sources): Result<Schema, HausError<never>> =>
  attempt(() => {
    const collected = collect(sources)
    const reached = new Map<string, Package>()
    const resolver = resolverOf(sources, collected, reached)
    const entryText = sources.files.get(sources.entry)!
    const file = parseSchemaFile(entryText, { ...entryOf(sources, collected, reached), resolver })
    const { instances, definitions } = reach(file)
    const packages = new Map([...reached.values()].sort((a, b) => (a.name < b.name ? -1 : 1)).map((p) => [p.name, p]))
    return schemaOf<{}, never>({ file, ...handlesOf(file), packages, warnings: file.warnings, codecs: new Map(), instances, definitions })
  }, isPlainHausError)

/** Why the type `id` can't have a codec (packages.md §7), or undefined. */
const noCodecReason = (schema: Schema<unknown, unknown>, id: string): string | undefined => {
  const hash = id.indexOf("#")
  const name = id.slice(hash + 1)
  if (id.startsWith("prelude#") && name in PRELUDE_ARITY) return `${name} has type parameters: set the codec for the types it is applied to`
  const d = schema.definitions.get(id)
  if (d === undefined) return undefined
  if (d.params.length > 0) return `${name} has type parameters (${d.params.join(", ")}): set the codec for a type that uses it, or for its arguments`
  if (d.template.stream) {
    const item = d.template.body.kind === "ref" ? d.template.body.instance.name : "its items' type"
    return `${name} is a Stream: set the codec for ${item}`
  }
  return undefined
}

/** A codec for `Id` with the host type `B` and the error `E`, whatever the type it decodes from. */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
type CodecFor<Id extends string, B, E> = Codec<Id, any, B, E>

/** The schema `Schema<H, E>` with a codec for `Id` to `B` failing with `E2`. */
type WithCodec<H, E, Id extends string, B, E2> = Schema<Omit<H, Id> & { readonly [K in Id]: B }, E | E2>

const withCodecOn = <H, E, Id extends string, B, E2>(schema: Schema<H, E>, codec: CodecFor<Id, B, E2>): Result<WithCodec<H, E, Id, B, E2>, HausError<never>> =>
  attempt(() => {
    const c = codec as unknown as Codec<string, unknown, unknown, unknown>
    if (c?._tag !== "Codec") throw new HausConfigError("withCodec takes a codec (Codec.make)")
    if (schema.codecs.has(c.id)) throw new HausConfigError(`two codecs for ${c.id}: set one codec per type`)
    const why = noCodecReason(schema as Schema<unknown, unknown>, c.id)
    if (why !== undefined) throw new HausConfigError(`a codec for ${c.id} would never run: ${why}`)
    const known = BUILT_IN_TYPE_IDS.has(c.id) || schema.file.typeIds.has(c.id)
    const warnings: (SchemaWarning | CodecWarning)[] = known ? [...schema.warnings] : [...schema.warnings, { code: "unused-codec", id: c.id, message: `a codec is set for ${c.id}, but no type has that id: it never runs` }]
    const next = schemaOf<Omit<H, Id> & { readonly [K in Id]: B }, E | E2>({ ...schema, warnings, codecs: new Map([...schema.codecs, [c.id, c]]) })
    // Built now: a codec that can't apply somewhere is reported here (`codec-unreachable`).
    next.engine()
    return next
  }, isPlainHausError)

const withCodec: {
  <Id extends string, B, E2>(codec: CodecFor<Id, B, E2>): <H, E>(schema: Schema<H, E>) => Result<WithCodec<H, E, Id, B, E2>, HausError<never>>
  <H, E, Id extends string, B, E2>(schema: Schema<H, E>, codec: CodecFor<Id, B, E2>): Result<WithCodec<H, E, Id, B, E2>, HausError<never>>
} = ((...args: unknown[]) =>
  isSchema(args[0]) ? withCodecOn(args[0], args[1] as CodecFor<string, unknown, unknown>) : (s: Schema<unknown, unknown>) => withCodecOn(s, args[0] as CodecFor<string, unknown, unknown>)) as never

// ── decoding and encoding ────────────────────────────────────

/** Options of decoding: the limits of spec §7 and the work budget of a call. */
export type DecodeOptions = h.Limits

/** Options of encoding: the limits, and `revealSecrets` (spec §15, "Encoding a secret"). */
export interface EncodeOptions extends h.Limits {
  /** Write every `Secret` in full. Off by default: a secret is refused, `cannot-encode` at the secret. */
  readonly revealSecrets?: boolean
}

/** The engine's schema of a type handle in `schema`; a handle the schema doesn't have is a HausConfigError. */
const engineSchema = (schema: Schema<unknown, unknown>, type: Type | StreamType): h.AnySchema => {
  if (typeof type !== "object" || type === null || (type._tag !== "Type" && type._tag !== "StreamType")) throw new HausConfigError("expected a type handle (Type)")
  const builtin = builtinSchema(type.id)
  if (builtin !== undefined) return builtin(schema)
  const inst = schema.instances.get(type.id)
  if (inst === undefined) throw new HausConfigError(`the schema has no type ${type.id}${schema.definitions.has(type.id) ? " without parameters" : ""}`)
  return schema.engine().schemaOf(inst)
}

/** The schema of a prelude or std/time type by its id, with its codec: decoding with `Prelude.Decimal` alone. */
const builtinSchema = (id: string): ((schema: Schema<unknown, unknown>) => h.AnySchema) | undefined => {
  if (!BUILT_IN_TYPE_IDS.has(id) || id.slice(id.indexOf("#") + 1) in PRELUDE_ARITY) return undefined
  return (schema) => {
    const text = id.startsWith("std/time#") ? `import std/time (${id.slice(9)})\ntype X = ${id.slice(9)}` : `type X = ${id.slice(8)}`
    const file = parseSchemaFile(text)
    const codec = schema.codecs.get(id)
    return fromSchemaFile(file, { codecs: codec === undefined ? [] : [engineCodec(codec)] }).schemas["X"]!
  }
}

/** Decode errors a decoder gives: syntax and decoding, and the configuration's. */
const isDecodeError = (e: unknown): e is HausError => isHausError(e)

/** `f` on a schema's type, with every error as a Result's failure. */
const run = <A>(f: () => A): Result<A, HausError> => attempt(f, isDecodeError)

/** The decoded value of a whole text: one value, or for a stream type every item. */
const decodeText = (s: h.AnySchema, stream: boolean, text: string, options: DecodeOptions): unknown => {
  if (!stream) return h.parse(s, text, options)
  return Object.freeze(wholeItems(text, withDefaults(options), (v, i) =>
    placed(() => decodeItem(s, v, options, i), (path, code) => placeInText(text, path, code, options, undefined, true))))
}

/** Item `i` of a stream, its errors at `$[i]`. */
const decodeItem = (s: h.AnySchema, v: Value, options: DecodeOptions, i: number): unknown => {
  try {
    return h.decode(s, v, options)
  } catch (e) {
    if (isValueDecodeError(e)) throw e.at([i, ...e.path])
    throw e
  }
}

type Decoded<F extends TypeLambda, H> = TypeOf<F, H>

const dual3 = <S, T, I, O>(f: (schema: S, type: T, input: I, options?: never) => O) =>
  ((schema: S, type: T, ...rest: [] | [I, never?]) => (rest.length === 0 ? (input: I, options?: never) => f(schema, type, input, options) : f(schema, type, rest[0] as I, rest[1]))) as never

/**
 * Decode haus text with a type of the schema (spec §15): one value, or for
 * a stream type (`type Log = Stream Entry`) the items. Rules and codecs are
 * applied; a secret is a `Secret`.
 *
 *   Schema.decode(schema, Order)(text)          // Result<Order, HausError>
 *   Schema.decode(schema, Order, text)
 *   pipe(text, Schema.decode(schema, Order))
 */
const decode: {
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>): (text: string, options?: DecodeOptions) => Result<Decoded<F, H>, HausError<E>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: StreamType<F>): (text: string, options?: DecodeOptions) => Result<readonly Decoded<F, H>[], HausError<E>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>, text: string, options?: DecodeOptions): Result<Decoded<F, H>, HausError<E>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: StreamType<F>, text: string, options?: DecodeOptions): Result<readonly Decoded<F, H>[], HausError<E>>
} = dual3((schema: Schema<unknown, unknown>, type: Type | StreamType, text: string, options?: DecodeOptions) =>
  run(() => decodeText(engineSchema(schema, type), type._tag === "StreamType", text, options ?? {})))

/** Decode a parsed `Value` with a type of the schema (spec §15). */
const decodeValue: {
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>): (value: Value, options?: DecodeOptions) => Result<Decoded<F, H>, HausError<E>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>, value: Value, options?: DecodeOptions): Result<Decoded<F, H>, HausError<E>>
} = dual3((schema: Schema<unknown, unknown>, type: Type, value: Value, options?: DecodeOptions) =>
  run(() => (isValue(value) ? h.decode(engineSchema(schema, type), value, options ?? {}) : (() => {
    throw new HausConfigError("decodeValue takes a haus Value")
  })())))

/**
 * Encode a host value with a type of the schema into a haus `Value` (spec
 * §15): rules and codecs applied, the value checked as the constructors
 * check one (spec §7). A `Secret` is refused (`cannot-encode`) unless
 * `revealSecrets`.
 */
const encode: {
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>): (value: Decoded<F, H>, options?: EncodeOptions) => Result<Value, HausError<never>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>, value: Decoded<F, H>, options?: EncodeOptions): Result<Value, HausError<never>>
} = dual3((schema: Schema<unknown, unknown>, type: Type, value: unknown, options?: EncodeOptions) => run(() => h.encode(engineSchema(schema, type), value, options ?? {})))

/** Options of writing with a schema: the layout (spec §11) and the encoder's options. */
export interface WriteSchemaOptions extends EncodeOptions {
  readonly style?: NonNullable<FormatOptions["style"]>
  readonly indent?: number
  readonly width?: number
}

/**
 * Encode and write as haus text (spec §11): one value, or for a stream type
 * the items, each followed by a comma. Fails as `encode` does, and for an
 * indent or width that isn't a whole number (`WriteOptions`).
 */
const stringify: {
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>): (value: Decoded<F, H>, options?: WriteSchemaOptions) => Result<string, HausError<never>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: StreamType<F>): (values: Iterable<Decoded<F, H>>, options?: WriteSchemaOptions) => Result<string, HausError<never>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>, value: Decoded<F, H>, options?: WriteSchemaOptions): Result<string, HausError<never>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: StreamType<F>, values: Iterable<Decoded<F, H>>, options?: WriteSchemaOptions): Result<string, HausError<never>>
} = dual3((schema: Schema<unknown, unknown>, type: Type | StreamType, value: unknown, options?: WriteSchemaOptions) =>
  run(() => {
    const o = options ?? {}
    for (const k of ["indent", "width"] as const) {
      const issue = o[k] === undefined ? undefined : wholeOptionIssue(k, o[k])
      if (issue !== undefined) throw new HausConfigError(issue)
    }
    const s = engineSchema(schema, type)
    if (type._tag === "StreamType") return h.formatAll(s, value as Iterable<unknown>, { ...o, stream: true })
    return h.stringify(s, value, o)
  }))

/** Read the schema-based JSON of a type (spec §16.3). */
const fromJson: {
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>): (json: string, options?: DecodeOptions) => Result<Decoded<F, H>, HausError<E>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>, json: string, options?: DecodeOptions): Result<Decoded<F, H>, HausError<E>>
} = dual3((schema: Schema<unknown, unknown>, type: Type, json: string, options?: DecodeOptions) => run(() => h.fromJson(engineSchema(schema, type), json, options ?? {})))

/** Write the schema-based JSON of a value of a type (spec §16.3): a secret only with `revealSecrets`. */
const toJson: {
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>): (value: Decoded<F, H>, options?: EncodeOptions) => Result<string, HausError<never>>
  <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>, value: Decoded<F, H>, options?: EncodeOptions): Result<string, HausError<never>>
} = dual3((schema: Schema<unknown, unknown>, type: Type, value: unknown, options?: EncodeOptions) => run(() => h.toJson(engineSchema(schema, type), value, options ?? {})))

/**
 * A Standard Schema (standardschema.dev) of a type of the schema, for
 * libraries that take one: its input is haus text or a parsed `Value`.
 */
const standard = <H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F>): StandardSchemaV1<string | Value, Decoded<F, H>> => ({
  "~standard": {
    version: 1,
    vendor: "haus",
    validate: (input: unknown): StandardSchemaV1.Result<Decoded<F, H>> => {
      const r = typeof input === "string" ? decode(schema, type, input) : isValue(input) ? decodeValue(schema, type, input) : undefined
      if (r === undefined) return { issues: [{ message: "expected haus text or a parsed haus Value" }] }
      if (r._tag === "Success") return { value: r.success }
      const e: HausError = r.failure
      return { issues: [{ message: e.reason, ...("path" in e ? { path: e.path } : {}) }] }
    },
  },
})

/**
 * Decode a stream of haus text (spec §6) with a type, item by item, as the
 * chunks arrive: each item a Result; after a failure the stream ends.
 */
async function* decodeStream<H, E, F extends TypeLambda>(schema: Schema<H, E>, type: Type<F> | StreamType<F>, source: import("./stream.js").ChunkSource, options: DecodeOptions = {}): AsyncGenerator<Result<Decoded<F, H>, HausError<E>>, void, undefined> {
  let s: h.AnySchema
  try {
    s = engineSchema(schema as Schema<unknown, unknown>, type)
  } catch (e) {
    if (isHausError(e)) return void (yield Result.fail(e as HausError<E>))
    throw e
  }
  const items = h.decodeStream(s, source, options)
  for (;;) {
    let next: IteratorResult<unknown>
    try {
      next = await items.next()
    } catch (e) {
      if (isHausError(e)) return void (yield Result.fail(e as HausError<E>))
      throw e
    }
    if (next.done === true) return
    yield Result.succeed(next.value as Decoded<F, H>)
  }
}

/**
 * Mark a type as read and written very often: `decode` and `stringify` use
 * generated code for it (`new Function`, or code `@haus-fmt/import` built
 * ahead). Values, texts and errors are the same.
 */
const optimize = <H, E>(schema: Schema<H, E>, type: Type): Schema<H, E> => {
  try {
    h.optimize(engineSchema(schema as Schema<unknown, unknown>, type))
  } catch {
    // A type the schema doesn't have: nothing to optimize.
  }
  return schema
}

/**
 * A TypeScript module (the text of a `.ts` file) with the types of the
 * schema's entry file and their handles, typed: write it next to the schema,
 * import from it, and `Schema.decode(schema, Order)` knows its type.
 *
 *   writeFileSync("order.types.ts", text)
 *   import { Order } from "./order.types.ts"          // the type and its handle
 *
 * The handles name the types by id (`./order#Order`), so they fit every
 * compile of the schema from the same root. Without a file to keep in step:
 * `@haus-fmt/import`, which makes the same module for an import of the
 * schema file. Fails (HausConfigError) for a schema whose types would be
 * written out in more than 64 Mi characters of names.
 */
const declarations = (schema: Schema<unknown, unknown>, options: DeclarationOptions = {}): Result<string, HausConfigError> =>
  attempt(() => schemaDeclarations(schema.file, { ...options, handles: "made" }), (e): e is HausConfigError => e instanceof HausConfigError)

/**
 * Compiled schemas (spec §14, §15, packages.md §7):
 *
 * - `Schema.compile(sources)`: `Result<Schema, HausError<never>>`.
 * - `Schema.withCodec(codec)` (or `Schema.withCodec(schema, codec)`): the
 *   schema with a codec; two for one id, or one for a type that can't have
 *   one, is a HausConfigError.
 * - `Schema.decode`, `Schema.decodeValue`, `Schema.encode`, `Schema.stringify`,
 *   `Schema.fromJson`, `Schema.toJson`: `(schema, type)(input)` or
 *   `(schema, type, input)`, each a Result.
 * - `Schema.decodeStream`, `Schema.standard`, `Schema.optimize`.
 * - `Schema.declarations(schema)`: a TypeScript module of its types and handles.
 */
export const Schema = Object.freeze({ compile, withCodec, decode, decodeValue, encode, stringify, fromJson, toJson, decodeStream, standard, optimize, declarations, is: isSchema })

// ── for tools ────────────────────────────────────────────────

/** @internal The engine's schema of a type in a compiled schema (for first-party tools: @haus-fmt/effect, @haus-fmt/import). */
export const engineSchemaOf = (schema: Schema<unknown, unknown>, type: Type | StreamType): h.AnySchema => engineSchema(schema, type)

/**
 * A type's rule as a check-only run checks it (packages.md §6): the type's
 * id, and why its rule rejects the value at the type's place (decoded
 * without codecs, as decoding hands it), or undefined. The checks of a value
 * and its parts share a `session` (`ruleSession`), so that each is decoded once.
 */
export interface CheckRule {
  readonly type: string
  readonly check: (value: Value, session?: h.RuleSession) => string | undefined
}

/** The rules to check by instance: each named type's, or undefined. */
export type CheckRules = (inst: Instance) => CheckRule | undefined

/** The rules of the types, by instance, run on what `engine` decodes without codecs. */
const checkRulesOf = (engine: () => CompiledSchemaFile): CheckRules => (inst) => {
  if (inst.args.length > 0 || inst.definition.rule === undefined) return undefined
  const check = engine().ruleOf(inst)
  return check === undefined ? undefined : { type: inst.definition.id, check }
}

/**
 * The rules of a compiled schema, for checking only (packages.md §6;
 * `checkText(schema, …)` checks them by default): each type's rule run on
 * the value as decoding hands it, without codecs, so checking and decoding
 * accept the same values.
 */
export const checkRules = (schema: Schema<unknown, unknown>): CheckRules => checkRulesOf(schema.engine)

/**
 * @internal The rules a check-only run of a schema file alone checks
 * (`checkText(file, …)`): the rules written in its files, its packages' and
 * standard modules' schemas included, as `checkText(schema, …)` checks them.
 */
export const fileCheckRules = (file: SchemaFile): CheckRules => {
  let engine: CompiledSchemaFile | undefined
  return checkRulesOf(() => (engine ??= fromSchemaFile(file)))
}

/**
 * @internal The entry file's text and the options to parse it with
 * (`parseSchemaFile`), its imports answered from the sources as a compile
 * answers them: for tools that parse a schema file themselves (checks,
 * hovers, declarations). Throws HausPackageError for packages that can't be
 * given together (an official package replaced).
 */
export const parseOptionsOf = (sources: Sources): { readonly text: string; readonly options: ParseSchemaOptions } => {
  const collected = collect(sources)
  const reached = new Map<string, Package>()
  return { text: sources.files.get(sources.entry)!, options: { ...entryOf(sources, collected, reached), resolver: resolverOf(sources, collected, reached) } }
}

/**
 * @internal For first-party tools and tests: the schema file at `path` read
 * through `files` with its sources, and the options to parse it with
 * (`parseSchemaFile`), its imports answered as a compile answers them.
 * Throws the read's HausError.
 */
export const schemaFileAt = (path: string, files: FilesSync, options: ReadSourcesOptions = {}): { readonly text: string; readonly options: ParseSchemaOptions } => {
  const sources = readSourcesSync(path, files, options)
  if (sources._tag === "Failure") throw sources.failure
  return parseOptionsOf(sources.success)
}
