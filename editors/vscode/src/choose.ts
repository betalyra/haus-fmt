// The schema of a data file without one next to it. haus looks through the project only when the user asks it to, with
// "Search Schemas in Workspace". A choice is kept in memory only (by the server), until the window is closed or reloaded.
import * as vscode from "vscode"
import type { LanguageClient } from "vscode-languageclient/node"
import { CHOOSE, type ChooseParams, type SchemaInUse, type TypeRef } from "@haus-fmt/language-server/protocol"
import { pickType } from "./pick"

export const SEARCH = "haus.chooseSchema"
export const SEARCH_TITLE = "Search Schemas in Workspace"
/** What a click on the status bar opens, where there is no schema or a chosen one. It searches nothing. */
export const SCHEMA_MENU = "haus.schemaMenu"

interface Action extends vscode.QuickPickItem {
  readonly run: () => unknown
}

/** `chosen`: called after a type was chosen for a document. */
export function chooser(client: LanguageClient, inUseBy: (document: vscode.TextDocument) => SchemaInUse | undefined, chosen: (document: vscode.TextDocument) => Promise<void>): vscode.Disposable {
  const uriOf = (document: vscode.TextDocument) => client.code2ProtocolConverter.asUri(document.uri)
  const use = (document: vscode.TextDocument, ref: TypeRef | null) => client.sendRequest(CHOOSE, { uri: uriOf(document), ref } satisfies ChooseParams)
  const open = (uri: string) => vscode.commands.executeCommand("vscode.open", vscode.Uri.parse(uri))

  const active = (): vscode.TextDocument | undefined => {
    const document = vscode.window.activeTextEditor?.document
    return document?.languageId === "haus" ? document : undefined
  }

  const search = async (): Promise<void> => {
    const document = active()
    if (document === undefined) return
    const schema = inUseBy(document)?.schema
    if (schema !== undefined && schema.chosen === undefined) {
      const show = `Open ${schema.file}`
      const answer = await vscode.window.showInformationMessage(`This file already has a schema: ${schema.file}, next to it.`, show)
      if (answer === show && schema.uri !== undefined) await open(schema.uri)
      return
    }
    const picked = await pickType(client, { uri: uriOf(document) }, "Which type is this file?")
    if (picked === undefined) return
    await use(document, picked.ref)
    await chosen(document)
  }

  const menu = async (): Promise<void> => {
    const document = active()
    if (document === undefined) return
    const schema = inUseBy(document)?.schema
    const again: Action = { label: `$(search) ${SEARCH_TITLE}`, run: search }
    const actions: Action[] = schema === undefined
      ? [again, { label: "$(sparkle) Draft a schema from this data", run: () => vscode.commands.executeCommand("haus.inferSchema") }]
      : [
          ...(schema.uri === undefined ? [] : [{ label: `$(go-to-file) Open ${schema.file}`, run: () => open(schema.uri!) }]),
          { label: `$(close) Stop using ${schema.type}`, run: () => use(document, null) },
          again,
        ]
    const picked = await vscode.window.showQuickPick(actions, { placeHolder: schema === undefined ? "This file has no schema" : `This file is checked as ${schema.type}` })
    await picked?.run()
  }

  return vscode.Disposable.from(vscode.commands.registerCommand(SEARCH, search), vscode.commands.registerCommand(SCHEMA_MENU, menu))
}
