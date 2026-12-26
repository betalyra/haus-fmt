/**
 * Schema packages as values (packages.md §3): a package's manifest text and
 * schema text, checked as a package read from a directory is (its manifest,
 * the limits), with the packages its schema imports (a library's bundle
 * carries them). Its rules are in its schema, in the rule language
 * (packages.md §6), and load with it.
 *
 *   const acme = Package.make({ manifest, schema })               // Result<Package, …>
 *
 * A library that publishes a schema package exports one (a *bundle*); a
 * program gives it to a compile (`Sources.withPackage`). The official
 * packages (`@haus-fmt/money`, `@haus-fmt/geo`, `@haus-fmt/net`) are built in: nothing gives
 * them, and a copy given must be the built-in one byte for byte.
 */
import { quoteText } from "./chars.js"
import { HausPackageError, HausSyntaxError, isHausError, START, type ErrorCode, type HausError } from "./errors.js"
import { Parser, withDefaults } from "./parser.js"
import { attempt, type Result } from "./result.js"
import { isPackageName } from "./schema-file.js"
import type { Value } from "./value.js"

/** The largest manifest, in bytes (spec §13.3). */
export const MAX_MANIFEST_BYTES = 64 * 1024
/** The largest schema file, in bytes (spec §13.3). */
export const MAX_SCHEMA_BYTES = 1024 * 1024
const MAX_NAME = 214
/** The scope of the official packages (core §13.3 `name`, packages.md §3): no other package may have a name in it. */
const RESERVED_SCOPE = "@haus-fmt/"
/** The official packages this library has built in (official.ts): the only names in `@haus-fmt/`. */
export const OFFICIAL_NAMES: ReadonlySet<string> = new Set(["@haus-fmt/money", "@haus-fmt/geo", "@haus-fmt/net"])
/** A semantic version (SemVer 2.0), with pre-release and build. ASCII digits only. */
export const SEMVER = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-((?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*)(?:\.(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$/

/** Where a package came from, for messages and for which one wins (packages.md §2). */
export type PackageOrigin =
  | { readonly kind: "built-in" }
  | { readonly kind: "value" }
  | { readonly kind: "directory"; readonly path: string }
  | { readonly kind: "folder"; readonly path: string }

export interface Package {
  readonly _tag: "Package"
  /** The manifest's name: `@acme/orders`. */
  readonly name: string
  /** The manifest's version: `1.2.0`. */
  readonly version: string
  /** The manifest's text, `package.haus`. */
  readonly manifest: string
  /** The schema's text, `schema.haus`, its rules included. */
  readonly schema: string
  /** The packages its schema imports (a bundle's direct dependencies). */
  readonly dependencies: readonly Package[]
  readonly origin: PackageOrigin
}

/** UTF-8 length of `s` (a string without lone surrogates). */
export const utf8Length = (s: string): number => new TextEncoder().encode(s).length

/** A lone surrogate has no UTF-8 form (spec §4): such text can't be a file's. */
const wellFormed = (s: string): boolean => !/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(s)

const fail = (code: ErrorCode, reason: string): never => {
  throw new HausPackageError(reason, code)
}

/** What a manifest says (core §13.3, packages.md §4): its name and version, and whether it has the field `rules` of packages draft 0.2. */
export interface Manifest {
  readonly name: string
  readonly version: string
  /** The field `rules` of packages draft 0.2 is there: `package-manifest` where an import reaches the package (packages.md §4). */
  readonly rulesField: boolean
}

/**
 * Read a manifest's text (core §13.3): at most 64 KiB, one record, `name` a
 * lowercase `@org/name`, `version` a semantic version. Other fields are
 * ignored here; whether `rules` is there is noted. Throws HausPackageError
 * `package-manifest`; `shown` names the manifest in messages.
 */
export const readManifest = (text: string, shown: string): Manifest => {
  const bad = (why: string): never => fail("package-manifest", `${shown} is not a valid manifest: ${why}`)
  if (!wellFormed(text)) fail("invalid-utf8", `${shown} is not UTF-8 text`)
  if (utf8Length(text) > MAX_MANIFEST_BYTES) bad(`it is larger than ${MAX_MANIFEST_BYTES / 1024} KiB`)
  let values: Value[]
  try {
    values = new Parser(text, START, withDefaults({})).parseSequence()
  } catch (e) {
    // Where, not what: the message would quote the file.
    if (e instanceof HausSyntaxError) return bad(`it is not valid haus (${e.code} at ${e.line}:${e.column})`)
    throw e
  }
  const [value] = values
  if (values.length !== 1 || value?.kind !== "record") return bad(`it must be one record: { name: "@org/name", version: "1.2.0" }`)
  const field = (key: string): string => {
    const f = value.fields.get(key)
    return f?.kind === "string" ? f.value : bad(`it needs a string field ${key}`)
  }
  const name = field("name")
  const version = field("version")
  if (!isPackageName(name) || name.length > MAX_NAME) {
    bad(`the name "${quoteText(name)}" is not a lowercase @org/name (a-z, 0-9, - . _, each part starting with a letter or digit and not node_modules, at most ${MAX_NAME} characters)`)
  }
  if (name.startsWith(RESERVED_SCOPE) && !OFFICIAL_NAMES.has(name)) {
    bad(`the name "${quoteText(name)}" is in the scope ${RESERVED_SCOPE}, reserved for the official packages built in (${[...OFFICIAL_NAMES].join(", ")})`)
  }
  if (!SEMVER.test(version)) bad(`the version "${quoteText(version)}" is not a semantic version like 1.2.0`)
  return { name, version, rulesField: value.fields.has("rules") }
}

/**
 * Why a package can't be used, if its manifest has the field `rules` of
 * packages draft 0.2 (packages.md §4: `package-manifest`, reported where an
 * import reaches the package): its rules belong in its `schema.haus`, and it
 * would otherwise load with them unchecked. Undefined for every other package.
 */
export const rulesFieldProblem = (p: Package): string | undefined =>
  readManifest(p.manifest, p.name).rulesField
    ? `${p.name}: its manifest has the field rules of packages draft 0.2, which is no longer valid: a package's rules are written in its schema.haus, in the rule language (rules.md)`
    : undefined

/** A schema text as a package's (core §13.3): UTF-8, at most 1 MiB. */
export const checkSchemaText = (text: string, shown: string): void => {
  if (!wellFormed(text)) fail("invalid-utf8", `${shown} is not UTF-8 text`)
  if (utf8Length(text) > MAX_SCHEMA_BYTES) fail("file-too-large", `${shown} is larger than ${MAX_SCHEMA_BYTES / 1024 / 1024} MiB`)
}

/** What `Package.make` takes: a package as plain data. */
export interface PackageData {
  /** The manifest's text (`package.haus`). */
  readonly manifest: string
  /** The schema's text (`schema.haus`), its rules included. */
  readonly schema: string
  /** The packages its schema imports, for a library's bundle (packages.md §3). */
  readonly dependencies?: readonly Package[]
}

/** @internal A package from its texts, for the readers and the built-in packages. Throws HausPackageError. */
export const packageOf = (data: PackageData, origin: PackageOrigin): Package => {
  const shown = origin.kind === "directory" || origin.kind === "folder" ? `${origin.path}/package.haus` : "the package's manifest"
  const m = readManifest(data.manifest, shown)
  checkSchemaText(data.schema, `${m.name}: its schema.haus`)
  return Object.freeze({
    _tag: "Package",
    name: m.name,
    version: m.version,
    manifest: data.manifest,
    schema: data.schema,
    dependencies: Object.freeze([...(data.dependencies ?? [])]),
    origin,
  })
}

const isPackage = (u: unknown): u is Package => typeof u === "object" && u !== null && (u as { _tag?: unknown })._tag === "Package"

const make = (data: PackageData): Result<Package, HausError> => attempt(() => packageOf(data, { kind: "value" }), isHausError)

/**
 * Package values (packages.md §3): `Package.make({ manifest, schema,
 * dependencies? })`, a package from plain data (a file, a database, memory),
 * checked as a directory's would be except for files: its manifest, the
 * limits.
 */
export const Package = Object.freeze({ make, is: isPackage })

/** Two packages are one when their manifest and schema are the same byte for byte (core §13.3). */
export const sameTexts = (a: Package, b: Package): boolean => a.manifest === b.manifest && a.schema === b.schema

/** How a package is named in a message: its name and where it came from. */
export const shownPackage = (p: Package): string =>
  p.origin.kind === "directory" || p.origin.kind === "folder" ? `${quoteText(p.version)} in ${p.origin.path}` : p.origin.kind === "built-in" ? `${quoteText(p.version)} (built in)` : `${quoteText(p.version)} (given as a value)`
