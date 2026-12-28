/** What is wrong with a file: its problems, with their places, before they are the protocol's diagnostics. */
import {
  checkText, HausPackageError, HausSchemaFileError, HausSyntaxError, infer, MAX_ERRORS, MAX_HINTS, parseDocument,
  type CheckIssue, type CheckReport, type Inference, type MissingImport, type SchemaFile, type Value,
} from "@haus-fmt/haus/internal"
import { NOT_IN_SCHEMA } from "./protocol.js"
import { SettingsError, type Compiled, type SchemaLink } from "./schemas.js"

export interface Problem {
  readonly severity: "error" | "warning" | "information" | "hint"
  readonly message: string
  readonly start: number
  readonly end: number
  readonly code?: string
  /** The schema that says so, instead of the format. */
  readonly schema?: string
  /** Struck through: a deprecated type, field or tag. */
  readonly deprecated?: true
  /** For a known type used without its import: what to import. */
  readonly missingImport?: MissingImport
}

/** The code of a schema file's error for a known type used without its import. */
export const MISSING_IMPORT = "missing-import"

/** A data file that parses: its values with their places. */
export interface Parsed {
  readonly values: Value[]
  readonly comments: [number, number][]
  readonly inference: Inference
}

export interface DataCheck {
  readonly problems: readonly Problem[]
  /** Absent for a text with a syntax error. */
  readonly parsed?: Parsed
  /** What the schema's check found, if there is a schema. */
  readonly report?: CheckReport
}

const syntaxProblem = (text: string, e: HausSyntaxError): Problem => {
  // Offsets are UTF-16, like the protocol's positions; highlight the character at the error (the name, for a missing import).
  const missing = e instanceof HausSchemaFileError ? e.missingImport : undefined
  return {
    severity: "error",
    message: e.reason,
    start: e.offset,
    end: Math.min(e.offset + (missing?.name.length ?? 1), text.length),
    ...(missing ? { code: MISSING_IMPORT, missingImport: missing } : {}),
  }
}

/** An error of a schema's check, or a hint: a deprecated field or tag (spec §14), or one that isn't in the schema. */
const issueProblem = (schema: string) => (issue: CheckIssue): Problem => ({
  severity: issue.severity,
  message: issue.message,
  start: issue.start,
  end: issue.end,
  ...(issue.code === "deprecated" ? { code: "deprecated", deprecated: true as const }
    : issue.severity === "hint" ? { code: NOT_IN_SCHEMA }
    // A package's rule's rejection names the rule (packages.md §6).
    : issue.code === "rule-rejected" ? { code: "rule-rejected" } : {}),
  // A syntax error of the data (no path) is the parser's, as without a schema.
  // (`in`: the path, whole, is made only when read, and a problem doesn't show it.)
  ...("path" in issue ? { schema } : {}),
})

/** The check stops after MAX_ERRORS errors, and reports at most MAX_HINTS hints (spec §14): say so. */
const notes = (report: CheckReport, schema: string): Problem[] => {
  const note = (message: string): Problem => ({ severity: "information", message, start: 0, end: 0, schema })
  return [
    ...(report.stopped ? [note(`stopped after ${MAX_ERRORS} errors: fix these to see the rest`)] : []),
    ...(report.moreHints > 0 ? [note(`${report.moreHints} more hints not shown (at most ${MAX_HINTS})`)] : []),
  ]
}

/**
 * Checks a data text, with its schema if it has one: `unusable` says why the
 * schema can't be used, if so. With a schema, the syntax error is among the
 * check's issues: a stream is read item by item, so the errors of the items
 * before it are there too (spec §14).
 */
export function checkDataFile(text: string, schema: (SchemaLink & Compiled) | undefined, unusable?: string): DataCheck {
  const problems: Problem[] = unusable === undefined ? [] : [{ severity: "error", message: unusable, start: 0, end: 0 }]
  const report = schema && checkText(schema.schema, schema.type, text)
  if (report !== undefined) {
    const name = schema!.path.split(/[\\/]/).pop()!
    problems.push(...report.issues.map(issueProblem(name)), ...notes(report, name))
  }
  let parsed: Parsed | undefined
  try {
    const { values, comments } = parseDocument(text)
    parsed = { values, comments, inference: infer(values) }
  } catch (e) {
    if (!(e instanceof HausSyntaxError)) throw e
    if (report === undefined) problems.push(syntaxProblem(text, e))
  }
  return { problems, ...(parsed === undefined ? {} : { parsed }), ...(report === undefined ? {} : { report }) }
}

/** Checks a schema text: `compile` compiles it with its imports. */
export function checkSchemaFile(text: string, compile: () => Compiled): { readonly problems: readonly Problem[]; readonly file?: SchemaFile } {
  try {
    const { file } = compile()
    return {
      file,
      // An attribute this version doesn't define, a case with no schema-based JSON form, a deprecated type (struck through).
      problems: file.warnings.map((w): Problem => ({
        severity: w.kind === "deprecated" ? "hint" : "warning",
        message: w.message,
        start: w.offset,
        end: w.end,
        ...(w.kind === "deprecated" ? { deprecated: true } : {}),
      })),
    }
  } catch (e) {
    // The packages or folders of haus.packages can't be used (one was removed, say), the root doesn't contain the file,
    // or an error of the package layer with no place in the file (a package's manifest, two packages with one name).
    if (e instanceof SettingsError || e instanceof HausPackageError) return { problems: [{ severity: "error", message: e.message, start: 0, end: 0 }] }
    if (e instanceof HausSyntaxError) return { problems: [syntaxProblem(text, e)] }
    throw e
  }
}
