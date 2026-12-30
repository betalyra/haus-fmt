/**
 * The internals of `@haus-fmt/haus`, for its first-party tools (the Effect
 * binding, the import tool, the editor extension) and tests: the text layer,
 * the schema engine and the editor services as functions that throw the
 * package's errors. Not a stable API: applications use `@haus-fmt/haus`,
 * whose fallible functions give Results.
 */
import { HausSyntaxError, locate, START } from "./errors.js"
import { checkText, Parser, withDefaults, type Limits } from "./parser.js"
import type { Value } from "./value.js"

export {
  ERROR_CODES, errorCode, errorDocs, errorHint, errorJson, formatPath, formatShownPath, causeMessage, HausCodecRejectedError, HausConfigError, HausDecodeError, HausEncodeError, HausRuleRejectedError, HausPackageError, HausSyntaxError, isErrorCode, isHausError, isValueDecodeError, messageKey, messagePath, payloadHint,
  type CasePayload, type ErrorCategory, type ErrorCode, type ErrorDetails, type ErrorJson, type HausError, type Path, type Position, type ValueDecodeError,
} from "./errors.js"
export {
  equalsJson, fromHausJson, fromHausJsonLines, fromHausJsonValue, hausJsonDepth, importJson, importJsonLines, importJsonValue, isJsonObject, jsonDepth, jsonObject, JsonNumber,
  JsonPlaces, parseJson, parseJsonLines, placeInJson, stringifyJson, toHausJson, toHausJsonLines, toHausJsonValue, type Json, type JsonLinesOptions, type JsonObject,
} from "./json.js"
export {
  canBeNull, fromBase64, fromSchemaBasedJson, toBase64, toSchemaBasedJson, type JsonCase, type JsonRecordType, type JsonType, type JsonVariantType,
} from "./json-schema-based.js"
export { DEFAULT_LIMITS, limitsIssue, MAX_DEPTH, MAX_SUPPORTED_DEPTH, STACK_NEEDED_MB, type Limits } from "./parser.js"
export { placeInText } from "./places.js"
export { parseStream, StreamReader, type ChunkSource, type StreamOptions } from "./stream.js"
export { longerWritten, uncheckedArr, uncheckedBytes, uncheckedNum, uncheckedRec, uncheckedStr, uncheckedVariant } from "./value.js"
export { arr, bytes, isContainer, isValue, num, rec, str, Value, variant, type HArray, type HBytes, type HNumber, type HRecord, type HString, type HVariant, type Located, type Part, type ValueConstructors } from "./value.js"
export { format, quote, stringify, wholeOptionIssue, type FormatOptions, type FormatStyle } from "./format.js"
export { canonical, compare, compareCodePoints, equals, hash, hashAll } from "./canonical.js"
export { checkUnchanged } from "./written.js"
export { floatText, floatValue, specialFloat, toFloat, toFloat32, toFloat64, type FloatType } from "./float.js"
export { isNormalizedNumber, normalizeNumber, numberLimitIssue } from "./number.js"
export { quoteKey, quoteNames, unpairedSurrogate } from "./chars.js"
export { infer, inferSchema, type InferOptions } from "./infer-schema.js"
export { HausInferenceError, inferenceProblems, MAX_INFERENCE_PROBLEMS, printShape, recursiveNames, RecordShape, resolve, Shape, VariantShape, type Inference, type InferenceProblem, type PrintOptions } from "./infer.js"
export { attempt, pipe, Result, type Failure, type Success } from "./result.js"

/**
 * Parse a complete text into its sequence of top-level values, within
 * `limits` (spec §7; the defaults for those not given). Throws
 * HausSyntaxError, and a RangeError for a `maxDepth` above
 * MAX_SUPPORTED_DEPTH (512).
 */
export function parseAll(text: string, limits: Partial<Limits> = {}): Value[] {
  const within = withDefaults(limits)
  checkText(text, within)
  return new Parser(text, undefined, within).parseSequence()
}

/**
 * Like `parseAll`, but every value carries `start`/`end` offsets and records
 * carry `keySpans`. Slower; meant for editors and language servers.
 */
export function parseWithLocations(text: string, limits: Partial<Limits> = {}): Value[] {
  const within = withDefaults(limits)
  checkText(text, within)
  return new Parser(text, undefined, within, true).parseSequence()
}

/** Values with locations plus the [start, end) span of every comment (for editors). */
export function parseDocument(text: string, limits: Partial<Limits> = {}): { values: Value[]; comments: [number, number][] } {
  const within = withDefaults(limits)
  checkText(text, within)
  const parser = new Parser(text, undefined, within, true)
  const values = parser.parseSequence()
  return { values, comments: parser.comments }
}

/**
 * Parse a complete text that must contain exactly one value. Not one value
 * (none, or several) is `not-one-value` at the end of the input (spec §8),
 * once the whole text has parsed.
 */
export function parse(text: string, limits: Partial<Limits> = {}): Value {
  const values = parseAll(text, limits)
  if (values.length !== 1) {
    const end = locate(text, text.length, START)
    throw new HausSyntaxError(`expected exactly one value, found ${values.length}`, end.offset, end.line, end.column, "not-one-value", { expected: "one value", found: `${values.length} values` })
  }
  return values[0]!
}
export {
  ATTRIBUTES, buildingCost, BUILTINS, compileReport, deprecation, HausSchemaFileError, Instance, instanceOf, MAX_SCHEMA_BYTES, ModuleError, nodesOf, parseSchemaFile, partsOf, STD_MODULES, withoutAttributes,
  type Attribute, type Builtin, type Case, type Definition, type Field, type FileWarnings, type ModuleResolver, type ParseSchemaOptions, type Payload, type RecordType,
  type ResolvedModule, type SchemaFile, type SchemaWarning, type SchemaWarningKind, type StdType, type Type, type TypeNode, type VariantType,
} from "./schema-file.js"
export { importHint, moduleOfType, OFFICIAL_EXTENSIONS, quoteText, schemaOutline, type MissingImport, type SchemaOutline } from "./schema-file.js"
export { importEdits, missingImports, type ImportEdit } from "./schema-imports.js"
export { BUILT_IN_TYPE_IDS, unusedCodecs, type CodecWarning } from "./codec-ids.js"
export { Secret } from "./secret.js"
export { checkStdTime, isStdTimeType, STD_TIME_TYPES, type StdTimeType } from "./std-time.js"
export {
  checkUuid, Date, DateTime, Decimal, Duration, Instant, isUuid, makeUuid, Time, TimeZone, YearMonth, ZonedDateTime,
  type Branded, type BrandedCompanion, type StdTimeHost, type Uuid as UuidText,
} from "./host.js"
export {
  dateAsPlainDate, globalTemporal, plainDateToHaus, plainYearMonthToHaus, yearMonthAsPlainYearMonth,
  type PlainDate, type PlainYearMonth, type TemporalPlainDate, type TemporalPlainYearMonth,
} from "./temporal.js"
export { Uuid, UUID_ID, type Uuid$ } from "./uuid.js"
export { checkData, checkText, describeType, MAX_ERRORS, MAX_HINTS, type CheckIssue, type CheckOptions, type CheckReport, type CheckSchema } from "./check.js"
export { codeBlock, codeSpan, contextOf, describeValue, hoverAt, hoverContext, hoverMarkdown, hoverText, TAG_NOTES, type HoverContext, type HoverInfo } from "./hover.js"
export { completeAt, Nesting, placeAt, snippetText, suggestAt, timeText, tokens, typeAt, type Completion, type Frame, type Place, type Role, type Token } from "./complete.js"
export { HausValidationError, parseWith, parseWithAsync, type StandardSchemaV1 } from "./standard.js"
export { parsePlain, plainDeclarations, toPlain } from "./plain.js"
export {
  compileSchemaFile, fromSchemaFile, nameCounter, schemaDeclarations, definitionDoc, deprecatedDoc, type Codec as EngineCodec, type CompiledSchemaFile, type CompileOptions, type DeclarationOptions, type FromSchemaFileOptions, type ModuleOptions,
} from "./schema-compile.js"
export { Files, type FileKind, type FilesSync } from "./files.js"
export { slashes } from "./paths.js"
export { reaching } from "./reach.js"
export { writtenTypes, type WrittenTypes } from "./shared-types.js"
export {
  folderWalk, isSchemaFile, MANIFEST, MAX_FOLDER_ENTRIES, MAX_READ, PACKAGE_SCHEMA, packageWalk, readPackage, readPackages, runAsync, runSync, sourcesWalk, UNANSWERED,
  type FileRequest, type ReadSourcesOptions, type Walk,
} from "./read.js"
export { checkRules, Codec, fileCheckRules, engineSchemaOf, parseOptionsOf, schemaFileAt, Schema, Sources, sourcesOf, type DecodeOptions, type EncodeOptions, type Folder, type ReadFailure, type CheckRule, type CheckRules, type WriteSchemaOptions } from "./compile.js"
export { Package, packageOf, readManifest, rulesFieldProblem, type Manifest, type PackageData, type PackageOrigin } from "./package.js"
export { geo, money, net, OFFICIAL } from "./official.js"
export { Prelude, StdTime, Type as TypeHandle, type Builtin as BuiltinLambda, type Const, type Host, type StreamType, type TypeLambda, type TypeOf } from "./types.js"
export * as h from "./schema.js"
