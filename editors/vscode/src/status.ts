// The schema the active data file is checked with, in the status bar: "Order · order.schema.haus". A click opens it.
import * as vscode from "vscode"
import type { SchemaInUse } from "@haus-fmt/language-server/protocol"

export interface SchemaStatus extends vscode.Disposable {
  /** The server checked a file: this is its schema. */
  show(inUse: SchemaInUse): void
}

export function schemaStatus(): SchemaStatus {
  const item = vscode.window.createStatusBarItem("haus.schema", vscode.StatusBarAlignment.Right, 100)
  item.name = "haus schema"
  const known = new Map<string, SchemaInUse>()
  const update = () => {
    const document = vscode.window.activeTextEditor?.document
    const inUse = document?.languageId === "haus" ? known.get(document.uri.toString()) : undefined
    if (inUse === undefined) return item.hide()
    const { schema } = inUse
    item.backgroundColor = schema?.problem === undefined ? undefined : new vscode.ThemeColor("statusBarItem.warningBackground")
    if (schema === undefined) {
      item.text = "No schema"
      item.tooltip = "haus: this file has no schema next to it (order.schema.haus for order.haus).\nClick to draft one from its data."
      item.command = "haus.inferSchema"
    } else {
      item.text = `${schema.problem === undefined ? "" : "$(warning) "}${plain(schema.type)} · ${plain(schema.file)}`
      item.tooltip = schema.problem === undefined ? "haus: this file is checked with this schema.\nClick to open it." : `haus: the schema can't be used: ${schema.problem}\nClick to open it.`
      item.command = { title: "Open the schema", command: "vscode.open", arguments: [vscode.Uri.parse(schema.uri)] }
    }
    item.show()
  }
  const subscriptions = [
    item,
    vscode.window.onDidChangeActiveTextEditor(update),
    vscode.workspace.onDidCloseTextDocument((document) => known.delete(document.uri.toString())),
  ]
  return {
    show(inUse) {
      // The client may write the URI another way than VS Code (`%3A` in Windows drives).
      known.set(vscode.Uri.parse(inUse.uri).toString(), inUse)
      update()
    },
    dispose: () => subscriptions.forEach((s) => s.dispose()),
  }
}

/** A name in the status bar, where `$(…)` would be an icon. */
const plain = (name: string): string => name.replaceAll("$(", "$ (")
