/**
 * A schema written from data (`inferSchema`): the shapes of infer.ts, with
 * the types of the official packages told from the data by their schemas, so
 * `Money(19.90, EUR)` is `Money` with its import and not
 * `< Money Decimal < EUR > >`.
 */
import { overBytes } from "./chars.js"
import { parseOptionsOf, Sources } from "./compile.js"
import { isHausError } from "./errors.js"
import {
  HausInferenceError, inferShapes, PACKAGE_TYPE_NAMES, PACKAGE_TYPES, printWithDefinitions, problemsOf,
  type Inference, type PrintOptions, type ShapeOptions,
} from "./infer.js"
import { Result } from "./result.js"
import * as h from "./schema.js"
import { compileSchemaFile, type CompiledSchemaFile } from "./schema-compile.js"
import { MAX_SCHEMA_BYTES } from "./schema-file.js"
import { STD_TIME_TYPES } from "./std-time.js"
import type { HVariant, Value } from "./value.js"

const ENTRY = "types.schema.haus"
let compiled: CompiledSchemaFile | undefined
/** The packages' types, compiled the first time a value could be one. */
const packageTypes = (): CompiledSchemaFile => {
  if (compiled !== undefined) return compiled
  const imports = [...PACKAGE_TYPES].map(([name, types]) => `import ${name} (${types.join(", ")})`)
  const aliases = [...PACKAGE_TYPE_NAMES].map((t) => `type Is${t} = ${t}`)
  const sources = Sources.make(ENTRY, { [ENTRY]: [...imports, ...aliases].join("\n") })
  if (sources._tag === "Failure") throw sources.failure
  const { text, options } = parseOptionsOf(sources.success)
  return (compiled = compileSchemaFile(text, options))
}

/** Whether `v`, whose tag is a package type's name, is a value of that type, its rule included. */
const isOfPackageType = (v: HVariant): boolean => {
  const { schemas } = packageTypes()
  try {
    h.decode(schemas[`Is${v.tag}`]!, v)
    return true
  } catch (e) {
    if (isHausError(e)) return false
    throw e
  }
}

/** The shapes of the values, with the types of the standard modules and the official packages told from them. */
export const infer = (values: readonly Value[], options: Pick<ShapeOptions, "exclude"> = {}): Inference => inferShapes(values, { ...options, isOfPackageType })

export interface InferOptions extends PrintOptions {
  /**
   * Infer a schema even where the data has none: a position holding several
   * kinds becomes `Any`, and a tag seen in several forms is left out of its
   * (open) variant, each with a comment saying why.
   */
  readonly allowAny?: boolean
}

/**
 * A `.schema.haus` document describing the given values, or the positions
 * where no schema type fits them (`HausInferenceError`): several kinds at one
 * place, or a tag in several forms. With `allowAny`, those become `Any`, with
 * a comment. A place where nothing was seen (an empty array's elements, a
 * `Maybe` only seen as `None`) is always `Any`, with a comment saying what to
 * fill in. Types of the standard modules and the official packages are
 * imported (`Date`, `Money`) where every value there is one.
 */
export function inferSchema(values: readonly Value[], options: InferOptions = {}): Result<string, HausInferenceError> {
  const inference = infer(values)
  if (!options.allowAny) {
    const { problems, more } = problemsOf(inference, false)
    if (problems.length > 0) return Result.fail(new HausInferenceError(problems, more))
  }
  const text = printSchema(inference, options)
  if (overBytes(text, MAX_SCHEMA_BYTES)) {
    if (!options.allowAny) {
      return Result.fail(new HausInferenceError([{ kind: "too-large", path: "$", message: "the inferred schema is larger than 1 MiB: split it into smaller types or use a Map" }]))
    }
    return Result.succeed(tooLargeSchema(inference.documents))
  }
  return Result.succeed(text)
}

const schemaHeader = (documents: number): string =>
  `// Inferred from ${documents} value${documents === 1 ? "" : "s"}. Review before use:\n// optional fields, Int vs Decimal and open vs closed variants are guesses.\n\n`

const tooLargeSchema = (documents: number): string => {
  const note = "Any  // inferred schema is larger than 1 MiB: split it into smaller types or use a Map"
  return documents !== 1
    ? `${schemaHeader(documents)}type Item =\n  ${note}\n\ntype Root = Stream Item\n`
    : `${schemaHeader(documents)}type Root =\n  ${note}\n`
}

const printSchema = ({ root, documents }: Inference, options: PrintOptions): string => {
  const { body, definitions, imported } = printWithDefinitions(root, options)
  const imports: string[] = []
  for (const [from, types] of [["std/time", STD_TIME_TYPES], ["std/uuid", ["Uuid"]], ...PACKAGE_TYPES] as const) {
    const used = types.filter((t) => imported.has(t))
    if (used.length > 0) imports.push(`import ${from} (${used.join(", ")})`)
  }
  const header = schemaHeader(documents) + (imports.length > 0 ? `${imports.join("\n")}\n\n` : "")
  const type = (name: string, text: string) => `type ${name} =\n  ${text.replaceAll("\n", "\n  ")}\n`
  const defs = definitions.map(([name, text]) => "\n" + type(name, text)).join("")
  return documents !== 1
    ? `${header}${type("Item", body)}${defs}\ntype Root = Stream Item\n`
    : `${header}${type("Root", body)}${defs}`
}
