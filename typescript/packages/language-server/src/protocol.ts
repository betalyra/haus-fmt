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
    /** The schema file's name and URI. */
    readonly file: string
    readonly uri: string
    /** Why it can't be used, if so. */
    readonly problem?: string
  }
}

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
