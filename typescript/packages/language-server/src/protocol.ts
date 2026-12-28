/**
 * What the server and an editor's extension say to each other beyond the
 * standard protocol. Everything here is optional: a client that knows none
 * of it gets all the standard features.
 */

/** The settings of a workspace folder, as real absolute paths, checked by the client (trust, inside the workspace). */
export interface FolderSettings {
  /** `haus.packages`: each a package directory when it has a package.haus, otherwise a folder of packages. */
  readonly packages: readonly string[]
  /** The build's root: the folder itself unless `haus.root` gives another directory. */
  readonly root: string
  /** The folder is trusted: it may be looked through for schemas to choose from. */
  readonly search?: boolean
}

/** Client to server, a notification: the settings of each workspace folder, by the folder's path. */
export const SETTINGS = "haus/settings"
export type Settings = Readonly<Record<string, FolderSettings>>

/** Client to server: the whole document in a layout, or null while it has syntax errors. Comments are kept in pretty only. */
export const PRINT = "haus/print"
export interface PrintParams {
  readonly uri: string
  readonly style: "pretty" | "compact" | "minimised"
}

/** Client to server: a schema drafted from the document, or null while it has syntax errors. */
export const INFER_SCHEMA = "haus/inferSchema"
export interface InferSchemaParams {
  readonly uri: string
  /** Write `Any` where no schema type fits. */
  readonly allowAny?: boolean
}
/** The schema, or none and where no schema type fits the data (`path: message`), and how many more places there are. */
export type InferSchemaResult = { readonly schema: string | null; readonly problems: readonly string[]; readonly more: number } | null

/** Server to client, a notification: the schema a data file is checked with, after each check. */
export const SCHEMA_IN_USE = "haus/schemaInUse"
export interface SchemaInUse {
  readonly uri: string
  /** None: the file has no schema. */
  readonly schema?: {
    /** What the file's value is: `Order`, `Stream Event`; or `Root`, where the schema names nothing else. */
    readonly type: string
    /** The schema file's name and URI; for a type of a package, the package's name and no URI. */
    readonly file: string
    readonly uri?: string
    /** The user chose it (CHOOSE): it is not the schema next to the file. */
    readonly chosen?: true
    /** Why it can't be used, if so. */
    readonly problem?: string
  }
}

/** A type of a schema file (by its URI) or of a package (by its name, `@org/name`). */
export interface TypeRef {
  readonly from: string
  readonly type: string
}

/**
 * Client to server: check a data file with this type, or with null no longer.
 * The server keeps it in memory only, until it ends. A schema next to the
 * file always comes first.
 */
export const CHOOSE = "haus/choose"
export interface ChooseParams {
  readonly uri: string
  readonly ref: TypeRef | null
}

/** Client to server: every type a data file could have, the best fit first. Without `uri`: the types a new file could have, unchecked. */
export const TYPES = "haus/types"
export interface TypesParams {
  readonly uri?: string
}
export interface OfferedType {
  readonly ref: TypeRef
  /** `Order`, `Stream Event`. */
  readonly type: string
  /** Where it is: the schema file's path in the workspace, or the package. */
  readonly place: string
  /** The comment above it, its first line. */
  readonly doc?: string
  /** How the data fits: without errors, with `errors`, not at all (another shape of data), or not looked at. */
  readonly fit: "fits" | "errors" | "other" | "unchecked"
  readonly errors: number
  /** Fields and tags of the data that the type doesn't list. */
  readonly unlisted: number
  /** Where to make a new file of this type: next to the schema file, or undefined for a package's type. */
  readonly newFile?: string
}
export interface TypesResult {
  readonly types: readonly OfferedType[]
  /** Not everything was looked at: a limit of search.ts was reached. */
  readonly partial: boolean
  /** Schema files and packages that have errors, or can't be read. */
  readonly unusable: number
  /** The data has syntax errors and was never without them: nothing could be compared. */
  readonly unreadable?: true
}

/** Client to server: the text of a new data file of a type, with every required field; or null when no value can be written. */
export const NEW_FILE = "haus/newFile"
export interface NewFileParams {
  readonly ref: TypeRef
}
export type NewFileResult = { readonly text: string } | null

/** Client to server: JSON as haus, to put in place of a range of a data file; or null when it isn't JSON. */
export const FROM_JSON = "haus/fromJson"
export interface FromJsonParams {
  readonly uri: string
  readonly range: { readonly start: Position; readonly end: Position }
  readonly json: string
  /** Only if pasting the JSON as it is would mean something else, or nothing: for an offer. */
  readonly offer?: boolean
}
export type FromJsonResult = {
  readonly text: string
  /** The type it was read as (schema-based JSON); undefined: as plain data. */
  readonly type?: string
  /** The type for this place, which the JSON doesn't fit, and why: what is wrong first, with its place. */
  readonly misfit?: string
  readonly reason?: string
} | null

/**
 * Client to server: what to change after a typed character (Enter or `"`),
 * or null. The standard request for this (`onTypeFormatting`) can't say where
 * the cursor goes; a client that uses this one says so with
 * `initializationOptions: { typing: true }`, and the server doesn't offer
 * the standard one, so that nothing is typed twice.
 */
export const TYPED = "haus/typed"
export interface TypedParams {
  readonly uri: string
  /** The document's version after the character. */
  readonly version: number
  /** Where the cursor is after it. */
  readonly position: Position
  readonly character: "\n" | '"'
  /** One step of indentation. */
  readonly indent: string
}
export type TypedResult = {
  readonly edits: readonly { readonly range: { readonly start: Position; readonly end: Position }; readonly newText: string }[]
  /** Where the cursor goes; without it, it stays where it is in the text. */
  readonly cursor?: Position
} | null
export interface Position {
  readonly line: number
  readonly character: number
}
export interface InitializationOptions {
  readonly typing?: boolean
}

/** Diagnostic code of the "not in the schema" hints: a client may show them more quietly than other diagnostics. */
export const NOT_IN_SCHEMA = "not-in-schema"
