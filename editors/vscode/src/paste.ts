// JSON as haus: a command, and an offer in the paste menu when the clipboard has JSON that isn't haus as it is.
// Neither looks for a schema: without one in use, the JSON is plain data.
import * as vscode from "vscode"
import type { LanguageClient } from "vscode-languageclient/node"
import { FROM_JSON, type FromJsonParams, type FromJsonResult, type SchemaInUse } from "@haus-fmt/language-server/protocol"
import { SEARCH, SEARCH_TITLE } from "./choose"

/** A longer text is not looked at on every paste; the command takes it. */
const MAX_OFFERED = 1024 * 1024

/** JSON that became the whole value of a file, as plain data: where, and the document's version then. In memory, until the file changes. */
interface Pasted {
  readonly document: vscode.TextDocument
  readonly version: number
  readonly range: vscode.Range
  readonly json: string
}

export interface Pasting extends vscode.Disposable {
  /** A type was chosen for a document: if its value is still just what was pasted, reads the JSON again as that type. */
  readonly readAgain: (document: vscode.TextDocument) => Promise<void>
}

export function pasteJson(client: LanguageClient, inUseBy: (document: vscode.TextDocument) => SchemaInUse | undefined): Pasting {
  const read: Read = (document, range, json, offer, token) =>
    client.sendRequest<FromJsonResult>(FROM_JSON, {
      uri: client.code2ProtocolConverter.asUri(document.uri),
      range: { start: { line: range.start.line, character: range.start.character }, end: { line: range.end.line, character: range.end.character } },
      json,
      offer,
    } satisfies FromJsonParams, token)

  /** The last one: dropped at the file's first change. */
  let pasted: Pasted | undefined

  const command = vscode.commands.registerCommand("haus.pasteJson", async () => {
    const editor = vscode.window.activeTextEditor
    if (editor?.document.languageId !== "haus") return
    const { document, selection } = editor
    const { version } = document
    const from = document.offsetAt(selection.start)
    const around = document.getText().slice(0, from) + document.getText().slice(document.offsetAt(selection.end))
    const json = await vscode.env.clipboard.readText()
    const result = await read(document, selection, json, false)
    if (result === null) {
      void vscode.window.showWarningMessage("haus: there is no JSON in the clipboard.")
      return
    }
    // Typed on: the text is for another place.
    if (document.version !== version) return
    if (!(await editor.edit((edit) => edit.replace(selection, result.text)))) return
    if (result.misfit !== undefined) return misfit(result)
    if (inUseBy(document)?.schema !== undefined) return
    if (onlyComments(around)) {
      // VS Code may have written other line breaks: what is around the text tells where it ends.
      const end = document.getText().length - (around.length - from)
      pasted = { document, version: document.version, range: new vscode.Range(document.positionAt(from), document.positionAt(end)), json }
    }
    const answer = await vscode.window.showInformationMessage("haus: pasted as plain data. With a schema, dates, money and tags are read as such.", SEARCH_TITLE)
    if (answer !== SEARCH_TITLE) return
    // The file the message is about, if another one was opened since.
    await vscode.window.showTextDocument(document)
    await vscode.commands.executeCommand(SEARCH)
  })

  const readAgain = async (document: vscode.TextDocument): Promise<void> => {
    const last = pasted
    if (last?.document !== document || last.version !== document.version) return
    const result = await read(document, last.range, last.json, false)
    if (result === null || document.version !== last.version) return
    if (result.misfit !== undefined) return misfit(result)
    if (result.type === undefined) return
    const edit = new vscode.WorkspaceEdit()
    edit.replace(document.uri, last.range, result.text)
    await vscode.workspace.applyEdit(edit)
  }

  const changed = vscode.workspace.onDidChangeTextDocument(({ document, contentChanges }) => {
    if (pasted?.document === document && contentChanges.length > 0) pasted = undefined
  })
  const closed = vscode.workspace.onDidCloseTextDocument((document) => {
    if (pasted?.document === document) pasted = undefined
  })
  const all = vscode.Disposable.from(command, changed, closed, offerOnPaste(read))
  return { readAgain, dispose: () => all.dispose() }
}

/** Whether what is around a value is only blanks and comments. Not looked at when it is long: then the text just stays plain data. */
const onlyComments = (text: string): boolean => text.length <= 10_000 && text.replace(/\/\/[^\n]*|\/\*[^]*?\*\//g, "").trim() === ""

const misfit = ({ misfit, reason }: NonNullable<FromJsonResult>): void =>
  void vscode.window.showInformationMessage(`haus: this JSON isn't in the form haus gives ${misfit} in JSON, so it is plain data here: ${reason}.`)

type Read = (document: vscode.TextDocument, range: vscode.Range, json: string, offer: boolean, token?: vscode.CancellationToken) => Promise<FromJsonResult>

// ── the paste menu ───────────────────────────────────────────

/** The part of VS Code's paste API used here. It came with 1.97, and the extension runs on 1.91 too. */
interface PasteKind {
  append(...parts: string[]): PasteKind
}
interface PasteEdit {
  yieldTo?: readonly PasteKind[]
}
interface PasteApi {
  readonly DocumentDropOrPasteEditKind?: { readonly Empty: PasteKind; readonly Text: PasteKind }
  readonly DocumentPasteEdit?: new (insertText: string, title: string, kind: PasteKind) => PasteEdit
  readonly languages: {
    registerDocumentPasteEditProvider?(
      selector: vscode.DocumentSelector,
      provider: { provideDocumentPasteEdits(document: vscode.TextDocument, ranges: readonly vscode.Range[], data: vscode.DataTransfer, context: unknown, token: vscode.CancellationToken): Promise<PasteEdit[] | undefined> },
      metadata: { readonly providedPasteEditKinds: readonly PasteKind[]; readonly pasteMimeTypes: readonly string[] },
    ): vscode.Disposable
  }
}

/** "Paste JSON as haus" in the menu that appears after a paste. The paste itself stays as it is: nothing is converted without asking. */
function offerOnPaste(read: Read): vscode.Disposable {
  const { DocumentDropOrPasteEditKind: kinds, DocumentPasteEdit: Edit, languages } = vscode as unknown as PasteApi
  if (kinds === undefined || Edit === undefined || languages.registerDocumentPasteEditProvider === undefined) return new vscode.Disposable(() => {})
  const kind = kinds.Empty.append("haus", "json")
  return languages.registerDocumentPasteEditProvider({ language: "haus" }, {
    async provideDocumentPasteEdits(document, ranges, data, _context, token) {
      const json = await data.get("text/plain")?.asString()
      const [range] = ranges
      if (json === undefined || range === undefined || ranges.length !== 1 || json.length > MAX_OFFERED || !/^\s*[[{]/.test(json)) return undefined
      const result = await read(document, range, json, true, token)
      if (result === null) return undefined
      const edit = new Edit(result.text, "Paste JSON as haus", kind)
      edit.yieldTo = [kinds.Text]
      return [edit]
    },
  }, { providedPasteEditKinds: [kind], pasteMimeTypes: ["text/plain"] })
}
