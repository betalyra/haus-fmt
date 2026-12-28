// Choosing a schema and pasting JSON, with a stand-in for VS Code and for the server: what the user is asked, and what
// the server is asked. Nothing but "Search Schemas in Workspace" may ask for the types (haus/types), which searches.
import assert from "node:assert/strict"
import { createRequire } from "node:module"
import { fileURLToPath } from "node:url"
import * as esbuild from "esbuild"

const path = (p) => fileURLToPath(new URL(p, import.meta.url))
const { outputFiles } = await esbuild.build({
  stdin: { contents: 'export * from "./choose"; export * from "./paste"; export * from "./status"', resolveDir: path("../src"), loader: "ts" },
  bundle: true, write: false, platform: "node", format: "cjs", external: ["vscode"],
  alias: { "@haus-fmt/language-server/protocol": path("../../../typescript/packages/language-server/src/protocol.ts") },
})

// ── VS Code ──────────────────────────────────────────────────

class Position { constructor(line, character) { Object.assign(this, { line, character }) } }
class Range { constructor(start, end) { Object.assign(this, { start, end }) } }
class Disposable {
  constructor(f) { this.dispose = f }
  static from(...all) { return new Disposable(() => all.forEach((d) => d.dispose())) }
}
const listeners = new Set()
const document = {
  languageId: "haus", uri: { toString: () => "file:///x.haus" }, text: "", version: 1,
  getText() { return this.text },
  offsetAt({ line, character }) { return this.text.split("\n").slice(0, line).reduce((n, l) => n + l.length + 1, character) },
  positionAt(offset) { const before = this.text.slice(0, offset).split("\n"); return new Position(before.length - 1, before.at(-1).length) },
}
const replace = (range, text) => {
  document.text = document.text.slice(0, document.offsetAt(range.start)) + text + document.text.slice(document.offsetAt(range.end))
  document.version++
  for (const f of listeners) f({ document, contentChanges: [{ range, text }] })
}
const editor = { document, edit: async (f) => (f({ replace }), true) }
const commands = new Map()
const item = { show() {}, hide() {} }
let clipboard = ""
let messages = []
/** What the user answers: to the next message, menu and list. */
let answers = {}
const none = () => new Disposable(() => {})
const vscode = {
  Position, Range, Disposable,
  ThemeColor: class {}, Uri: { parse: (s) => ({ toString: () => s }) },
  QuickPickItemKind: { Separator: -1 }, StatusBarAlignment: { Right: 2 },
  CancellationTokenSource: class { token = {}; cancel() {} dispose() {} },
  WorkspaceEdit: class { edits = []; replace(_uri, range, text) { this.edits.push([range, text]) } },
  env: { clipboard: { readText: async () => clipboard } },
  languages: {},
  commands: { registerCommand: (id, f) => (commands.set(id, f), none()), executeCommand: async (id, ...args) => commands.get(id)?.(...args) },
  workspace: {
    isTrusted: true, onDidCloseTextDocument: none, applyEdit: async (e) => (e.edits.forEach(([r, t]) => replace(r, t)), true),
    onDidChangeTextDocument: (f) => (listeners.add(f), new Disposable(() => listeners.delete(f))),
  },
  window: {
    activeTextEditor: editor, onDidChangeActiveTextEditor: none, createStatusBarItem: () => item, showTextDocument: async () => editor,
    showWarningMessage: async (m) => void messages.push(m),
    showInformationMessage: async (m, ...buttons) => (messages.push(m), buttons.find((b) => b === answers.message)),
    showQuickPick: async (items) => (messages.push(items.map((i) => i.label.replace(/^\$\(.*?\) /, ""))), items.find((i) => i.label.includes(answers.menu))),
    createQuickPick() {
      const on = {}
      return { show() {}, dispose() {}, onDidAccept: (f) => (on.accept = f), onDidHide: (f) => (on.hide = f), set items(items) { this.selectedItems = items.filter((i) => i.label === answers.type); on.accept() } }
    },
  },
}

// ── the server ───────────────────────────────────────────────

let asked = []
let inUse
const order = { ref: { from: "file:///shop.schema.haus", type: "Order" }, type: "Order", place: "shop.schema.haus", fit: "errors", errors: 1, unlisted: 0 }
const server = {
  "haus/types": () => ({ types: [order], partial: false, unusable: 0 }),
  "haus/choose": ({ ref }) => (setInUse(ref && { type: ref.type, file: "shop.schema.haus", uri: ref.from, chosen: true }), null),
  "haus/fromJson": ({ json }) =>
    json === "no JSON" ? null
    : inUse.schema === undefined ? { text: `plain ${json}` }
    : json === "wrong" ? { text: "plain wrong", misfit: "Order", reason: "expected an object at $" }
    : { text: `order ${json}`, type: "Order" },
}
const client = {
  code2ProtocolConverter: { asUri: String },
  sendRequest: async (method, params) => (asked.push(method), server[method](params)),
}

const module = { exports: {} }
const require = createRequire(import.meta.url)
new Function("module", "exports", "require", outputFiles[0].text)(module, module.exports, (id) => (id === "vscode" ? vscode : require(id)))
const { chooser, pasteJson, schemaStatus } = module.exports
const status = schemaStatus()
const setInUse = (schema) => status.show((inUse = { uri: "file:///x.haus", ...(schema ? { schema } : {}) }))
const pasting = pasteJson(client, status.of)
chooser(client, status.of, pasting.readAgain)

/** A new file with `text`, all of `selected` in it selected; what running `command` asks the server, and says. */
const run = async (command, { text, selected = "", json = "", schema, ...answered }) => {
  if (text !== undefined) {
    document.text = text
    const at = text.indexOf(selected)
    editor.selection = new Range(document.positionAt(at), document.positionAt(at + selected.length))
    setInUse(schema)
  }
  ;[clipboard, answers, asked, messages] = [json, answered, [], []]
  await vscode.commands.executeCommand(command)
  return { asked, messages, text: document.text }
}
const PLAIN = "haus: pasted as plain data. With a schema, dates, money and tags are read as such."
const search = "Search Schemas in Workspace"

// ── the cases ────────────────────────────────────────────────

// The status bar: a menu, and no search until it is picked.
await run("none", { text: "{}" })
assert.equal(item.command, "haus.schemaMenu")
assert.deepEqual(await run(item.command, { text: "{}" }), { asked: [], messages: [[search, "Draft a schema from this data"]], text: "{}" })
assert.deepEqual((await run(item.command, { text: "{}", menu: search, type: "Order" })).asked, ["haus/types", "haus/choose"])
assert.deepEqual(await run(item.command, { menu: "Stop using" }), { asked: ["haus/choose"], messages: [["Open shop.schema.haus", "Stop using Order", search]], text: "{}" })
assert.equal(inUse.schema, undefined)

// Pasting without a schema: plain data, and no search.
assert.deepEqual(await run("haus.pasteJson", { text: "", json: "A" }), { asked: ["haus/fromJson"], messages: [PLAIN], text: "plain A" })
// Then a type: the same JSON again, in place of the plain data. Comments around it stay.
assert.deepEqual(await run("haus.pasteJson", { text: "// a\n{}\n/* b */", selected: "{}", json: "A", message: search, type: "Order" }), { asked: ["haus/fromJson", "haus/types", "haus/choose", "haus/fromJson"], messages: [PLAIN], text: "// a\norder A\n/* b */" })
await run("haus.pasteJson", { text: "", json: "A" })
assert.equal((await run("haus.chooseSchema", { type: "Order" })).text, "order A")
// It doesn't fit: said, and left as it is.
await run("haus.pasteJson", { text: "", json: "wrong" })
assert.match((await run("haus.chooseSchema", { type: "Order" })).messages[0], /plain data here: expected an object at \$\.$/)
assert.equal(document.text, "plain wrong")
// Changed since, or among other data: only chosen.
await run("haus.pasteJson", { text: "", json: "A" })
replace(new Range(new Position(0, 0), new Position(0, 0)), " ")
assert.deepEqual((await run("haus.chooseSchema", { type: "Order" })).asked, ["haus/types", "haus/choose"])
await run("haus.pasteJson", { text: "[1, ]", selected: "]", json: "A" })
assert.deepEqual((await run("haus.chooseSchema", { type: "Order" })).asked, ["haus/types", "haus/choose"])

// With a schema in use, and without JSON.
const schema = { type: "Order", file: "x.schema.haus", uri: "file:///x.schema.haus" }
assert.deepEqual(await run("haus.pasteJson", { text: "", json: "A", schema }), { asked: ["haus/fromJson"], messages: [], text: "order A" })
assert.match((await run("haus.pasteJson", { text: "", json: "wrong", schema })).messages[0], /expected an object at \$/)
assert.deepEqual(await run("haus.pasteJson", { text: "", json: "no JSON" }), { asked: ["haus/fromJson"], messages: ["haus: there is no JSON in the clipboard."], text: "" })
assert.deepEqual((await run("haus.chooseSchema", { text: "", schema })).asked, [])
console.log("choosing and pasting: ok")
