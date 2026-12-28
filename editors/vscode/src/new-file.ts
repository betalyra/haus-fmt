// "New File from a Schema": pick a type, pick where, and get a file with every required field to fill in.
import * as vscode from "vscode"
import type { LanguageClient } from "vscode-languageclient/node"
import { CHOOSE, NEW_FILE, type ChooseParams, type NewFileParams, type NewFileResult } from "@haus-fmt/language-server/protocol"
import { pickType } from "./pick"

const exists = async (uri: vscode.Uri): Promise<boolean> => {
  try {
    await vscode.workspace.fs.stat(uri)
    return true
  } catch {
    return false
  }
}

/** `order.haus`, or `order-2.haus` when that is there: a new file never suggests to replace one. */
async function free(uri: vscode.Uri): Promise<vscode.Uri> {
  for (let n = 1; n < 100; n++) {
    const next = n === 1 ? uri : uri.with({ path: uri.path.replace(/\.haus$/, `-${n}.haus`) })
    if (!(await exists(next))) return next
  }
  return uri
}

export function newFile(client: LanguageClient): vscode.Disposable {
  return vscode.commands.registerCommand("haus.newFile", async () => {
    const type = await pickType(client, {}, "Which type should the new file have?")
    if (type === undefined) return
    const made = await client.sendRequest<NewFileResult>(NEW_FILE, { ref: type.ref } satisfies NewFileParams)
    if (made === null) {
      void vscode.window.showWarningMessage(`haus: no value of ${type.type} can be written: each one would hold another, or its schema has errors.`)
      return
    }
    const folder = vscode.workspace.workspaceFolders?.[0]?.uri
    const place = type.newFile !== undefined ? vscode.Uri.parse(type.newFile) : folder && vscode.Uri.joinPath(folder, `${type.type.toLowerCase()}.haus`)
    const uri = await vscode.window.showSaveDialog({ ...(place === undefined ? {} : { defaultUri: await free(place) }), filters: { haus: ["haus"] }, title: `New ${type.type}`, saveLabel: "Create" })
    if (uri === undefined) return
    await vscode.workspace.fs.writeFile(uri, new TextEncoder().encode(made.text))
    // Used unless the file has a schema next to it, which always comes first.
    await client.sendRequest(CHOOSE, { uri: client.code2ProtocolConverter.asUri(uri), ref: type.ref } satisfies ChooseParams)
    await vscode.window.showTextDocument(uri)
  })
}
