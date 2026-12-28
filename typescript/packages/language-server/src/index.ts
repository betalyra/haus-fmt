/**
 * The features of the haus language server as plain functions: a text, a
 * cursor and schemas in, edits or suggestions out. No editor and no files,
 * so any tool can use them. `serve` puts them behind the protocol; the
 * program `haus-language-server` runs it.
 */
export { applyEdits, type Edit } from "./edits.js"
export { fixAll, habits, spelling, type Fix } from "./fixes.js"
export { foldsOf, type Fold } from "./folding.js"
export { fromJson, type FromJson } from "./json.js"
export { newFile } from "./new-file.js"
export { outlineOf, outlineOfSchema, type Entry } from "./outline.js"
export { checkDataFile, checkSchemaFile, type DataCheck, type Parsed, type Problem } from "./problems.js"
export { fitOf, rank, sampleOf, type Candidate, type Fit, type Ranked } from "./rank.js"
export { schemaHoverAt, type SchemaHover } from "./schema-hover.js"
export { serve } from "./server.js"
export { afterEnter, afterQuote, type Typed } from "./typing.js"
export { suggestAt, type Completion } from "@haus-fmt/haus/internal"
