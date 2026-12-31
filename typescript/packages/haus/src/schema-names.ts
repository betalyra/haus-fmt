/** The names a schema file may use without defining them: the prelude's types, the standard modules' and the official packages' (spec §13). */
import type { MissingImport } from "./errors.js"
import { STD_UUID_SCHEMA } from "./official-texts.js"

export const BUILTINS = [
  "String", "Bytes", "Bool", "Decimal", "Int",
  "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32", "UInt64",
  "Float32", "Float64", "Any",
] as const
export type Builtin = (typeof BUILTINS)[number]
const BUILTIN_SET: ReadonlySet<string> = new Set(BUILTINS)
export const isBuiltin = (name: string): name is Builtin => BUILTIN_SET.has(name)

/**
 * The built-in types of the standard modules (spec §13.2, §15), by module: std/time's, decoded as their checked
 * text, whose strings their rules in the module's schema define (std-time.ts).
 */
export const STD_MODULES = {
  "std/time": ["Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"],
} as const

/**
 * The standard modules that are schemas like a package's (spec §13.2): their texts, built in. An import of one
 * loads its schema, rules included, and its types have ids like `std/uuid#Uuid`.
 */
export const STD_SCHEMAS: Readonly<Record<string, string>> = { "std/uuid": STD_UUID_SCHEMA }

/** Modules that used to be standard, and where they went. */
export const MOVED_MODULES: Record<string, string> = { "std/money": "@haus-fmt/money" }
/** Packages that became standard modules (spec §13.2): an import of one that isn't found says where it went. */
export const MOVED_PACKAGES: Record<string, string> = { "@haus-fmt/uuid": "std/uuid" }
export type StdType = (typeof STD_MODULES)[keyof typeof STD_MODULES][number]

/**
 * The official extensions and their types, built into the library (spec/packages.md
 * §3); the table lets an unknown type say where it comes from.
 */
export const OFFICIAL_EXTENSIONS: Readonly<Record<string, readonly string[]>> = {
  "@haus-fmt/money": ["Money", "Currency"],
  "@haus-fmt/geo": ["LatLng", "BBox"],
  "@haus-fmt/net": ["Url", "HttpUrl", "Email", "Ipv4", "Ipv6", "Ip"],
}

/** The types of every standard module, by module. */
export const STD_TYPES: Readonly<Record<string, readonly string[]>> = { ...STD_MODULES, "std/uuid": ["Uuid"] }

/** The standard module or official extension that has a type of this name. */
export const moduleOfType = (name: string): string | undefined => MODULES.get(name)
const MODULES: ReadonlyMap<string, string> = new Map(Object.entries({ ...STD_TYPES, ...OFFICIAL_EXTENSIONS }).flatMap(([module, names]) => names.map((name) => [name, module] as const)))

/** How to get a known type into scope: its import (the official packages are built in). */
export const importHint = ({ module, name }: MissingImport): string => `import it with: import ${module} (${name})`

/** The prelude's generic types, by name, with how many arguments they take. */
export const PRELUDE_ARITY: Readonly<Record<string, number>> = { Array: 1, Map: 1, Maybe: 1, Result: 2, Secret: 1, Stream: 1 }
