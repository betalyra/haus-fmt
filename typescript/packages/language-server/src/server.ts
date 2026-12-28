/** The language server: the features behind the requests of the protocol. It owns the open documents and their checks, and no feature. */
import {
  contextOf, format, hoverAt, hoverMarkdown, importEdits, inferSchema, missingImports, parseDocument, suggestAt, type HoverContext, type MissingImport, type SchemaFile,
} from "@haus-fmt/haus/internal"
import {
  CodeActionKind, CompletionItemKind, DiagnosticSeverity, DiagnosticTag, FoldingRangeKind, InsertTextFormat, SymbolKind, TextDocuments, TextDocumentSyncKind,
  type CodeAction, type CompletionItem, type Connection, type Diagnostic, type DocumentSymbol, type FoldingRange, type Hover, type Range, type TextEdit,
} from "vscode-languageserver/node"
import { TextDocument } from "vscode-languageserver-textdocument"
import type { Edit } from "./edits.js"
import { fixAll, habits, spelling, touches, type Fix } from "./fixes.js"
import { foldsOf } from "./folding.js"
import { outlineOf, outlineOfSchema, type Entry } from "./outline.js"
import { checkDataFile, checkSchemaFile, MISSING_IMPORT, type DataCheck, type Parsed, type Problem } from "./problems.js"
import {
  INFER_SCHEMA, PRINT, SCHEMA_IN_USE, SETTINGS, TYPED,
  type InferSchemaParams, type InferSchemaResult, type InitializationOptions, type PrintParams, type SchemaInUse, type Settings, type TypedParams, type TypedResult,
} from "./protocol.js"
import { serveSchemas } from "./schema-requests.js"
import { schemaHoverAt } from "./schema-hover.js"
import { compileAlone, inUse, isUnusable, pathOf, Schemas, type Compiled, type SchemaLink } from "./schemas.js"
import { afterEnter, afterQuote } from "./typing.js"

/** A check that takes longer than this (ms) waits for a pause in the typing, as long as the check takes, and at most a second. */
const QUICK = 50
const LONGEST_PAUSE = 1000
/** A misspelled name in a hint is only corrected in a file up to this size: the fix checks the whole file again. */
const MAX_RECHECKED = 1024 * 1024
/** The fixes in one answer, and how many of them may check the whole file again. */
const MAX_FIXES = 50
const MAX_RECHECKS = 10

/** What the last check of a document found. */
interface Checked {
  readonly version: number
  readonly problems: readonly Problem[]
  readonly data?: DataCheck
  /** The quick fixes of a data file's text, found once it is asked for them. */
  fixes?: { readonly all: readonly Fix[]; readonly every: Fix | undefined }
}

const SEVERITIES = { error: DiagnosticSeverity.Error, warning: DiagnosticSeverity.Warning, information: DiagnosticSeverity.Information, hint: DiagnosticSeverity.Hint }
const SYMBOLS = { record: SymbolKind.Object, array: SymbolKind.Array, string: SymbolKind.String, bytes: SymbolKind.Array, number: SymbolKind.Number, variant: SymbolKind.EnumMember, type: SymbolKind.Class }
const COMPLETIONS = { field: CompletionItemKind.Field, tag: CompletionItemKind.EnumMember, value: CompletionItemKind.Value, snippet: CompletionItemKind.Snippet }
const FOLDS = { region: FoldingRangeKind.Region, comment: FoldingRangeKind.Comment, imports: FoldingRangeKind.Imports }

const rangeOf = (document: TextDocument, { start, end }: { readonly start: number; readonly end: number }): Range => ({ start: document.positionAt(start), end: document.positionAt(end) })
const textEdits = (document: TextDocument, edits: readonly Edit[]): TextEdit[] => edits.map((e) => ({ range: rangeOf(document, e), newText: e.newText }))

const diagnosticOf = (document: TextDocument, p: Problem): Diagnostic => ({
  range: rangeOf(document, p),
  severity: SEVERITIES[p.severity],
  source: p.schema === undefined ? "haus" : `haus (${p.schema})`,
  message: p.message,
  ...(p.code === undefined ? {} : { code: p.code }),
  ...(p.deprecated ? { tags: [DiagnosticTag.Deprecated] } : {}),
  ...(p.missingImport ? { data: p.missingImport } : {}),
})

/** Serves `connection` until it closes. */
export function serve(connection: Connection): void {
  const documents = new TextDocuments(TextDocument)
  const schemas = new Schemas((path) => documents.all().find((d) => pathOf(d.uri) === path)?.getText())
  const checked = new Map<string, Checked>()
  /** Last successful parse per data document, so outline and hover keep working while there's an error. */
  const parsed = new Map<string, Parsed>()
  /** The context of each data document hovered or outlined, for as long as its values and its schema stay the same. */
  const contexts = new Map<string, { readonly state: Parsed; readonly file: SchemaFile | undefined; readonly context: HoverContext }>()
  /** Last valid schema file per schema document. */
  const schemaFiles = new Map<string, SchemaFile>()
  /** The checks that wait, and how long the last one took. */
  const waiting = new Map<string, ReturnType<typeof setTimeout>>()
  const took = new Map<string, number>()
  /** How many folds the client can use. */
  let foldLimit = 5000

  connection.onInitialize(({ capabilities, initializationOptions }) => {
    foldLimit = capabilities.textDocument?.foldingRange?.rangeLimit ?? foldLimit
    const typing = (initializationOptions as InitializationOptions | undefined)?.typing === true
    return {
      serverInfo: { name: "haus" },
      capabilities: {
        textDocumentSync: TextDocumentSyncKind.Incremental,
        documentSymbolProvider: true,
        hoverProvider: true,
        documentFormattingProvider: true,
        foldingRangeProvider: true,
        // Not `{`, `[` and `,`: Enter right after them starts a new line, and must not take a suggestion.
        completionProvider: { triggerCharacters: [":", " ", "(", '"'] },
        codeActionProvider: { codeActionKinds: [CodeActionKind.QuickFix] },
        ...(typing ? {} : { documentOnTypeFormattingProvider: { firstTriggerCharacter: "\n" } }),
      },
    }
  })

  // ── checking ───────────────────────────────────────────────

  /** A data document's schema, or why it can't be used. */
  const schemaOf = (uri: string): { readonly schema?: SchemaLink & Compiled; readonly unusable?: string } => {
    try {
      const schema = schemas.of(uri)
      return schema === undefined ? {} : { schema }
    } catch (e) {
      if (isUnusable(e)) return { unusable: e.message }
      throw e
    }
  }

  /** The last values of a data document, with their types and which are secrets. Undefined when its schema can't be used: nothing says then which are. */
  const contextFor = (uri: string, state: Parsed): HoverContext | undefined => {
    const { schema, unusable } = schemaOf(uri)
    if (unusable !== undefined) return undefined
    const last = contexts.get(uri)
    if (last?.state === state && last.file === schema?.file) return last.context
    const context = schema ? contextOf(state.values, schema) : state
    contexts.set(uri, { state, file: schema?.file, context })
    return context
  }

  const found = (document: TextDocument): Checked => {
    const { uri, version } = document
    const text = document.getText()
    if (document.languageId === "haus-schema") {
      const path = pathOf(uri)
      const { problems, file } = checkSchemaFile(text, () => (path === undefined ? compileAlone(text) : schemas.compile(text, path)))
      if (file !== undefined) schemaFiles.set(uri, file)
      return { version, problems }
    }
    const { schema, unusable } = schemaOf(uri)
    const data = checkDataFile(text, schema, unusable)
    if (data.parsed !== undefined) parsed.set(uri, data.parsed)
    void connection.sendNotification(SCHEMA_IN_USE, inUse(uri, schemas.link(uri), schema, unusable) satisfies SchemaInUse)
    return { version, problems: data.problems, data }
  }

  const checkNow = (document: TextDocument): Checked => {
    const { uri, version } = document
    clearTimeout(waiting.get(uri))
    waiting.delete(uri)
    const started = performance.now()
    let result: Checked
    try {
      result = found(document)
    } catch (e) {
      // A bug: said in the file, and the server goes on with the others.
      connection.console.error(String((e as Error).stack ?? e))
      result = { version, problems: [{ severity: "error", message: `this file can't be checked: ${(e as Error).message}`, start: 0, end: 0 }] }
    }
    checked.set(uri, result)
    took.set(uri, performance.now() - started)
    void connection.sendDiagnostics({ uri, version, diagnostics: result.problems.map((p) => diagnosticOf(document, p)) })
    return result
  }

  /** Checks a document now, or after a pause when that takes long. */
  const check = (document: TextDocument): void => {
    const { uri } = document
    const last = took.get(uri) ?? 0
    if (last <= QUICK) return void checkNow(document)
    clearTimeout(waiting.get(uri))
    waiting.set(uri, setTimeout(() => {
      const now = documents.get(uri)
      if (now) checkNow(now)
    }, Math.min(last, LONGEST_PAUSE)))
  }

  /** What the check of the document as it is now found. */
  const current = (document: TextDocument): Checked => {
    const last = checked.get(document.uri)
    return last?.version === document.version ? last : checkNow(document)
  }

  const checkDataFiles = () => {
    for (const document of documents.all()) if (document.languageId === "haus") check(document)
  }

  documents.onDidChangeContent(({ document }) => {
    check(document)
    // A changed schema: check the open data files again.
    if (document.languageId === "haus-schema") checkDataFiles()
  })

  documents.onDidClose(({ document: { uri } }) => {
    clearTimeout(waiting.get(uri))
    for (const map of [waiting, took, checked, parsed, contexts, schemaFiles]) map.delete(uri)
    void connection.sendDiagnostics({ uri, diagnostics: [] })
  })

  connection.onNotification(SETTINGS, (settings: Settings) => {
    schemas.configure(settings)
    for (const document of documents.all()) check(document)
  })

  // A schema made, changed or removed outside the editor.
  connection.onDidChangeWatchedFiles(checkDataFiles)

  // ── features ───────────────────────────────────────────────

  connection.onCompletion(({ textDocument, position, context }): CompletionItem[] => {
    const document = documents.get(textDocument.uri)
    if (document?.languageId !== "haus") return []
    const text = document.getText()
    const offset = document.offsetAt(position)
    // A space suggests what goes after `key:` or on the line of a comma or bracket, not in an empty or finished line.
    if (context?.triggerCharacter === " " && !/[:,{[(][ \t]*$/.test(text.slice(Math.max(0, offset - 100), offset))) return []
    const { schema, unusable } = schemaOf(document.uri)
    // Without a schema that can be read, nothing says which values are secrets.
    if (unusable !== undefined) return []
    return suggestAt(text, offset, { schema }).map((c) => ({
      label: c.label,
      kind: COMPLETIONS[c.kind],
      detail: c.detail,
      insertTextFormat: InsertTextFormat.Snippet,
      sortText: c.sortText,
      filterText: c.filterText,
      textEdit: { range: rangeOf(document, { start: c.start, end: offset }), newText: (c.start === offset && text[offset - 1] === ":" ? " " : "") + c.insertText },
    }))
  })

  connection.onDocumentSymbol(({ textDocument: { uri } }) => {
    const document = documents.get(uri)
    if (!document) return []
    const symbol = (e: Entry): DocumentSymbol => ({
      name: e.name,
      detail: e.detail,
      kind: SYMBOLS[e.kind],
      range: rangeOf(document, { start: e.span[0], end: e.span[1] }),
      selectionRange: rangeOf(document, { start: e.selection[0], end: e.selection[1] }),
      children: e.children.map(symbol),
    })
    const schema = schemaFiles.get(uri)
    if (schema) return outlineOfSchema(schema).map(symbol)
    const state = parsed.get(uri)
    if (!state) return []
    const context = contextFor(uri, state)
    return outlineOf(state.values, context === undefined ? () => true : (v) => context.secrets?.has(v) ?? false).map(symbol)
  })

  connection.onFoldingRanges(({ textDocument: { uri } }): FoldingRange[] => {
    const document = documents.get(uri)
    if (!document) return []
    return foldsOf(document.getText(), document.languageId === "haus-schema" ? "haus-schema" : "haus", foldLimit)
      .map((f) => ({ startLine: f.start, endLine: f.end, kind: FOLDS[f.kind] }))
  })

  connection.onHover(({ textDocument: { uri }, position }): Hover | null => {
    const document = documents.get(uri)
    if (!document) return null
    const offset = document.offsetAt(position)
    if (document.languageId === "haus-schema") {
      const info = schemaHoverAt(document.getText(), offset, schemaFiles.get(uri))
      return info ? { contents: { kind: "markdown", value: info.markdown }, range: rangeOf(document, info) } : null
    }
    const state = parsed.get(uri)
    const context = state && contextFor(uri, state)
    const info = context && hoverAt(context, offset)
    return info ? { contents: { kind: "markdown", value: hoverMarkdown(info) }, range: rangeOf(document, info) } : null
  })

  connection.onCodeAction(({ textDocument, range, context }): CodeAction[] => {
    const document = documents.get(textDocument.uri)
    if (!document) return []
    const text = document.getText()
    const action = (title: string, edits: readonly Edit[], diagnostics: Diagnostic[], isPreferred: boolean): CodeAction[] =>
      edits.length === 0 ? [] : [{ title, kind: CodeActionKind.QuickFix, diagnostics, isPreferred, edit: { changes: { [document.uri]: textEdits(document, edits) } } }]
    if (document.languageId === "haus-schema") {
      // A missing import: add it (to the module's import if there is one), and when more types of that module are missing, add them all at once.
      return context.diagnostics.flatMap((d) => {
        if (d.code !== MISSING_IMPORT) return []
        const { module, name } = d.data as MissingImport
        const all = missingImports(text).filter((m) => m.module === module).map((m) => m.name)
        return [
          ...action(`Import ${name} from ${module}`, importEdits(text, module, [name]), [d], true),
          ...(all.length > 1 ? action(`Add all missing imports from ${module} (${all.join(", ")})`, importEdits(text, module, all), [d], false) : []),
        ]
      })
    }
    const at = { start: document.offsetAt(range.start), end: document.offsetAt(range.end) }
    const fixes = fixesFor(document, text, at)
    return fixes.flatMap((f) => action(f.title, f.edits, context.diagnostics.filter((d) => touches(f, { start: document.offsetAt(d.range.start), end: document.offsetAt(d.range.end) })), f.preferred))
  })

  /** The quick fixes of a data document that are about something in `at`. */
  const fixesFor = (document: TextDocument, text: string, at: { readonly start: number; readonly end: number }): Fix[] => {
    const state = current(document)
    const { report, parsed: valid } = state.data ?? {}
    if (valid === undefined) {
      if (state.fixes === undefined) {
        const all = habits(text)
        state.fixes = { all, every: fixAll(text, all) }
      }
      const here = state.fixes.all.filter((f) => touches(f, at)).slice(0, MAX_FIXES)
      return here.length > 0 && state.fixes.every !== undefined ? [...here, state.fixes.every] : here
    }
    const schema = report && schemas.usable(document.uri)
    if (!report || !schema || text.length > MAX_RECHECKED) return []
    const errors = report.issues.filter((i) => i.severity === "error").length
    return report.issues.filter((i) => touches(i, at)).slice(0, MAX_RECHECKS).flatMap((i) => spelling(text, i, errors, (t) => checkDataFile(t, schema).report!) ?? [])
  }

  // ── typing ─────────────────────────────────────────────────

  const typed = (document: TextDocument, position: { line: number; character: number }, character: string, indent: string) => {
    const text = document.getText()
    const offset = document.offsetAt(position)
    return character === "\n" ? afterEnter(text, offset, document.languageId === "haus-schema" ? "haus-schema" : "haus")
      : character === '"' && document.languageId === "haus" ? afterQuote(text, offset, indent)
      : undefined
  }

  connection.onRequest(TYPED, ({ uri, version, position, character, indent }: TypedParams): TypedResult => {
    const document = documents.get(uri)
    // Typed on already: too late.
    if (document?.version !== version) return null
    const change = typed(document, position, character, indent)
    if (change === undefined) return null
    const edits = textEdits(document, change.edits)
    if (change.cursor === undefined) return { edits }
    const text = TextDocument.applyEdits(document, edits)
    return { edits, cursor: TextDocument.create(uri, document.languageId, 0, text).positionAt(change.cursor) }
  })

  connection.onDocumentOnTypeFormatting(({ textDocument, position, ch }): TextEdit[] => {
    const document = documents.get(textDocument.uri)
    const change = document && typed(document, position, ch, "")
    if (!document || !change) return []
    // The cursor goes to the end of a change around it, so only a change that ends at the cursor is right.
    const [edit] = change.edits
    return change.cursor === undefined || change.cursor === edit!.start + edit!.newText.length ? textEdits(document, change.edits) : []
  })

  serveSchemas(connection, schemas, {
    get: (uri) => {
      const document = documents.get(uri)
      return document?.languageId === "haus" ? document : undefined
    },
    values: (document) => (current(document).data?.parsed ?? parsed.get(document.uri))?.values,
    recheck: checkNow,
  })

  // ── the whole document ─────────────────────────────────────

  /** A data document in a layout; undefined on syntax errors (diagnostics show them), and for a text over the text limit. */
  const printed = (document: TextDocument, style: PrintParams["style"]): string | undefined => {
    const text = document.getText()
    // A file whose schema is a `Stream` is written as a stream, with a comma after a single item too (spec §11).
    const schema = schemas.usable(document.uri)
    const stream = schema?.file.definition(schema.type)?.template.stream === true
    try {
      const { values, comments } = parseDocument(text)
      return format(values, { style, source: text, comments, stream })
    } catch {
      return undefined
    }
  }

  connection.onDocumentFormatting(({ textDocument }): TextEdit[] => {
    const document = documents.get(textDocument.uri)
    if (!document || document.languageId === "haus-schema") return []
    const text = document.getText()
    const formatted = printed(document, "pretty")
    return formatted === undefined || formatted === text ? [] : textEdits(document, [{ start: 0, end: text.length, newText: formatted }])
  })

  connection.onRequest(PRINT, ({ uri, style }: PrintParams): string | null => {
    const document = documents.get(uri)
    return (document && printed(document, style)) ?? null
  })

  connection.onRequest(INFER_SCHEMA, ({ uri, allowAny }: InferSchemaParams): InferSchemaResult => {
    const state = parsed.get(uri)
    if (!state) return null
    const result = inferSchema(state.values, { allowAny: allowAny === true })
    return result._tag === "Success"
      ? { schema: result.success, problems: [], more: 0 }
      : { schema: null, problems: result.failure.problems.map((p) => `${p.path}: ${p.message}`), more: result.failure.more }
  })

  documents.listen(connection)
  connection.listen()
}
