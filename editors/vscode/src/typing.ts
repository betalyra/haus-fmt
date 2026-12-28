// After Enter and after `"`, asks the server what to add (a comma, a comment's `*`, the end of a text block) and moves the
// cursor there, which the standard protocol can't. As VS Code's own HTML extension closes its tags.
import * as vscode from "vscode"
import type { LanguageClient } from "vscode-languageclient/node"
import { TYPED, type TypedParams, type TypedResult } from "@haus-fmt/language-server/protocol"

const LANGUAGES = ["haus", "haus-schema"]

export function typing(client: LanguageClient): vscode.Disposable {
  return vscode.workspace.onDidChangeTextDocument(async ({ document, contentChanges, reason }) => {
    const editor = vscode.window.activeTextEditor
    // One cursor, typing: not undo or redo, not a change of another program.
    if (reason !== undefined || contentChanges.length !== 1 || editor?.document !== document || editor.selections.length !== 1 || !LANGUAGES.includes(document.languageId)) return
    const typed = typedIn(contentChanges[0]!)
    if (typed === undefined) return
    const { insertSpaces, tabSize } = editor.options
    const { version } = document
    const params: TypedParams = {
      uri: client.code2ProtocolConverter.asUri(document.uri),
      version,
      ...typed,
      indent: insertSpaces === false ? "\t" : " ".repeat(typeof tabSize === "number" ? tabSize : 2),
    }
    const result = await client.sendRequest<TypedResult>(TYPED, params)
    // Typed on: the answer is for another text.
    if (result === null || document.version !== version || vscode.window.activeTextEditor !== editor) return
    const done = await editor.edit(
      (edit) => result.edits.forEach(({ range, newText }) => edit.replace(new vscode.Range(at(range.start), at(range.end)), newText)),
      { undoStopBefore: false, undoStopAfter: false },
    )
    if (done && result.cursor !== undefined) {
      const cursor = at(result.cursor)
      editor.selection = new vscode.Selection(cursor, cursor)
      editor.revealRange(editor.selection)
    }
  })
}

const at = ({ line, character }: { readonly line: number; readonly character: number }): vscode.Position => new vscode.Position(line, character)

/** What was typed, with what VS Code adds by itself (indentation, closing quotes), and where the cursor is after it. */
function typedIn({ text, range }: vscode.TextDocumentContentChangeEvent): Pick<TypedParams, "character" | "position"> | undefined {
  // Between brackets, Enter makes two lines, with the cursor on the first.
  const enter = /^\r?\n([ \t]*)(?:\r?\n[ \t]*)?$/.exec(text)
  if (enter) return { character: "\n", position: { line: range.start.line + 1, character: enter[1]!.length } }
  if (/^"{1,4}$/.test(text)) return { character: '"', position: { line: range.start.line, character: range.start.character + 1 } }
  return undefined
}
