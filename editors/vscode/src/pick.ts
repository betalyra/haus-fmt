// A list of the types in the project's schemas and packages to pick from, filled once the server has looked at them.
import * as vscode from "vscode"
import type { LanguageClient } from "vscode-languageclient/node"
import { TYPES, type OfferedType, type TypesParams, type TypesResult } from "@haus-fmt/language-server/protocol"

interface Item extends vscode.QuickPickItem {
  readonly offered?: OfferedType
}

const many = (n: number, one: string): string => `${n} ${one}${n === 1 ? "" : "s"}`

/** How the data fits, in a few words. */
const fitText = ({ fit, errors, unlisted }: OfferedType): string => {
  const names = unlisted === 0 ? "" : `${many(unlisted, "name")} not in it`
  switch (fit) {
    case "fits": return names === "" ? "$(check) fits" : `$(check) fits, ${names}`
    // The check stops at 200 errors.
    case "errors": return `${errors >= 200 ? "200 or more errors" : many(errors, "error")}${names === "" ? "" : `, ${names}`}`
    case "other": case "unchecked": return ""
  }
}

const GROUPS: readonly (readonly [OfferedType["fit"], string])[] = [["fits", "fits this data"], ["errors", "fits with errors"], ["unchecked", "types"], ["other", "other data"]]

const separator = (label: string): Item => ({ label, kind: vscode.QuickPickItemKind.Separator })

function itemsOf(result: TypesResult): Item[] {
  const items = GROUPS.flatMap(([fit, label]): Item[] => {
    const types = result.types.filter((t) => t.fit === fit)
    return types.length === 0 ? [] : [separator(label), ...types.map((t) => ({ label: t.type, description: [t.place, fitText(t)].filter((x) => x !== "").join("  "), ...(t.doc === undefined ? {} : { detail: t.doc }), offered: t }))]
  })
  const notes = [
    ...(result.unreadable ? ["fix the syntax errors in this file to see which types fit"] : []),
    ...(result.partial ? ["this project has more schemas than were looked at"] : []),
    ...(result.unusable > 0 ? [`${many(result.unusable, "schema")} can't be used: they have errors`] : []),
    ...(vscode.workspace.isTrusted ? [] : ["trust this workspace to see its schemas"]),
  ]
  return [...items, ...notes.map(separator)]
}

/** Looks for the types, and gives the one the user picks; undefined for none. */
export async function pickType(client: LanguageClient, params: TypesParams, placeholder: string): Promise<OfferedType | undefined> {
  const pick = vscode.window.createQuickPick<Item>()
  const cancel = new vscode.CancellationTokenSource()
  pick.placeholder = placeholder
  pick.matchOnDescription = true
  pick.busy = true
  const picked = new Promise<Item | undefined>((resolve) => {
    pick.onDidAccept(() => resolve(pick.selectedItems[0]))
    pick.onDidHide(() => resolve(undefined))
  })
  pick.show()
  client.sendRequest<TypesResult | null>(TYPES, params, cancel.token).then(
    (result) => {
      if (result !== null) pick.items = itemsOf(result)
    },
    () => {}, // canceled: nobody looks at the list any more
  ).finally(() => (pick.busy = false))
  const item = await picked
  cancel.cancel()
  cancel.dispose()
  pick.dispose()
  return item?.offered
}
