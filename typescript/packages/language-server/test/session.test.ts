/**
 * A session with the built server (`pnpm build`) over standard input and
 * output, as an editor runs it. SERVER runs another one, such as the VS Code
 * extension's bundle (editors/vscode/dist/server.js).
 */
import { fork, spawn, type ChildProcess } from "node:child_process"
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { pathToFileURL } from "node:url"
import { afterAll, beforeAll, describe, expect, it } from "vitest"
import { createProtocolConnection, IPCMessageReader, IPCMessageWriter, StreamMessageReader, StreamMessageWriter, type CodeAction, type CompletionItem, type Diagnostic, type InitializeResult, type ProtocolConnection, type TextEdit } from "vscode-languageserver/node"
import { TextDocument } from "vscode-languageserver-textdocument"
import { CHOOSE, FROM_JSON, INFER_SCHEMA, NEW_FILE, NOT_IN_SCHEMA, PRINT, SCHEMA_IN_USE, SETTINGS, TYPED, TYPES, type FromJsonResult, type NewFileResult, type SchemaInUse, type TypedResult, type TypesResult } from "../src/protocol.js"
import { cursor } from "./cursor.js"

const main = process.env["SERVER"] ?? join(import.meta.dirname, "../dist/main.js")
const dir = realpathSync(mkdtempSync(join(tmpdir(), "haus-server-")))
const uriOf = (name: string) => pathToFileURL(join(dir, name)).toString()

const schemaText = `type Root = Stream Order
type Order = { id: Int, customer: String, status: Status, key?: Secret String }
type Status = < Pending | Shipped { tracking: String } >
`

/** A client of a server of its own. */
class Client {
  readonly documents = new Map<string, TextDocument>()
  readonly diagnostics = new Map<string, { readonly version: number | undefined; readonly items: readonly Diagnostic[] }>()
  readonly inUse = new Map<string, SchemaInUse>()
  private changed: (() => void)[] = []

  private constructor(readonly process: ChildProcess, readonly connection: ProtocolConnection) {
    connection.onNotification("textDocument/publishDiagnostics", (p: { uri: string; version?: number; diagnostics: Diagnostic[] }) => {
      this.diagnostics.set(p.uri, { version: p.version, items: p.diagnostics })
      this.changed.splice(0).forEach((f) => f())
    })
    connection.onNotification(SCHEMA_IN_USE, (p: SchemaInUse) => void this.inUse.set(p.uri, p))
    connection.listen()
  }

  /** Over standard input and output, or over Node's IPC, as the VS Code extension runs it. */
  static async start(initializationOptions?: object, ipc = false, options: { readonly nodeArgs?: readonly string[]; readonly env?: NodeJS.ProcessEnv } = {}): Promise<{ client: Client; capabilities: InitializeResult["capabilities"] }> {
    const execArgv = ["--max-old-space-size=1024", ...(options.nodeArgs ?? [])]
    const env = { ...globalThis.process.env, ...options.env }
    const process = ipc ? fork(main, ["--node-ipc"], { execArgv, env }) : spawn(globalThis.process.execPath, [...execArgv, main, "--stdio"], { stdio: ["pipe", "pipe", "inherit"], env })
    const client = new Client(process, ipc
      ? createProtocolConnection(new IPCMessageReader(process), new IPCMessageWriter(process))
      : createProtocolConnection(new StreamMessageReader(process.stdout!), new StreamMessageWriter(process.stdin!)))
    const { capabilities } = await client.connection.sendRequest<InitializeResult>("initialize", { processId: globalThis.process.pid, rootUri: pathToFileURL(dir).toString(), capabilities: {}, initializationOptions })
    await client.connection.sendNotification("initialized", {})
    return { client, capabilities }
  }

  /** `written`: how the editor writes the URI. */
  async open(name: string, text: string, written: (uri: string) => string = (uri) => uri): Promise<string> {
    const uri = written(uriOf(name))
    const document = TextDocument.create(uri, name.endsWith("schema.haus") ? "haus-schema" : "haus", 1, text)
    this.documents.set(uri, document)
    await this.connection.sendNotification("textDocument/didOpen", { textDocument: { uri, languageId: document.languageId, version: 1, text } })
    return uri
  }

  async change(uri: string, text: string): Promise<void> {
    const version = this.documents.get(uri)!.version + 1
    this.documents.set(uri, TextDocument.create(uri, this.documents.get(uri)!.languageId, version, text))
    await this.connection.sendNotification("textDocument/didChange", { textDocument: { uri, version }, contentChanges: [{ text }] })
  }

  /** The diagnostics of the document as it is now. */
  async checked(uri: string): Promise<readonly Diagnostic[]> {
    for (;;) {
      const found = this.diagnostics.get(uri)
      if (found?.version === this.documents.get(uri)!.version) return found.items
      await new Promise<void>((resolve) => this.changed.push(resolve))
    }
  }

  request<A>(method: string, uri: string, params: object = {}): Promise<A> {
    return this.connection.sendRequest<A>(method, { textDocument: { uri }, ...params })
  }

  at(uri: string, offset: number) {
    return this.documents.get(uri)!.positionAt(offset)
  }

  /** The suggestions at the cursor of a new text. */
  async complete(uri: string, marked: string, triggerCharacter?: string): Promise<CompletionItem[]> {
    const [text, offset] = cursor(marked)
    await this.change(uri, text)
    return this.request("textDocument/completion", uri, { position: this.at(uri, offset), context: triggerCharacter === undefined ? { triggerKind: 1 } : { triggerKind: 2, triggerCharacter } })
  }

  apply(uri: string, edits: readonly TextEdit[]): string {
    return TextDocument.applyEdits(this.documents.get(uri)!, [...edits])
  }

  async stop(): Promise<number | null> {
    const ended = new Promise<number | null>((resolve) => this.process.once("exit", resolve))
    await this.connection.sendRequest("shutdown")
    await this.connection.sendNotification("exit")
    return ended
  }
}

describe("a session over stdio", { timeout: 30_000 }, () => {
  let client: Client
  let capabilities: InitializeResult["capabilities"]
  beforeAll(async () => {
    writeFileSync(join(dir, "order.schema.haus"), schemaText)
    ;({ client, capabilities } = await Client.start())
  })
  afterAll(() => {
    client.process.kill("SIGKILL")
    rmSync(dir, { recursive: true, force: true })
  })

  it("says what it can do", () => {
    expect(capabilities).toMatchObject({
      hoverProvider: true, documentSymbolProvider: true, documentFormattingProvider: true, foldingRangeProvider: true,
      documentOnTypeFormattingProvider: { firstTriggerCharacter: "\n" }, codeActionProvider: { codeActionKinds: ["quickfix"] },
    })
  })

  it("a data file with its schema", async () => {
    const uri = await client.open("order.haus", '{ id: 1, customer: "Ada", status: Shiped { tracking: "x" }, key: "hunter2" },\n')
    const [hint] = await client.checked(uri)
    expect(hint).toMatchObject({ code: NOT_IN_SCHEMA, severity: 4, source: "haus (order.schema.haus)" })
    expect(client.inUse.get(uri)).toEqual({ uri, schema: { type: "Stream Order", file: "order.schema.haus", uri: uriOf("order.schema.haus") } })

    const [action] = await client.request<CodeAction[]>("textDocument/codeAction", uri, { range: hint!.range, context: { diagnostics: [] } })
    expect(action!.title).toBe("Change to Shipped")
    expect(client.apply(uri, action!.edit!.changes![uri]!)).toContain("status: Shipped {")

    const [edit] = await client.request<TextEdit[]>("textDocument/formatting", uri, { options: { tabSize: 2, insertSpaces: true } })
    expect(edit!.newText).toContain("  id: 1,\n")

    const hover = await client.request<{ contents: { value: string } }>("textDocument/hover", uri, { position: { line: 0, character: 3 } })
    expect(hover.contents.value).toContain("Int")
    const secret = await client.request<{ contents: { value: string } }>("textDocument/hover", uri, { position: { line: 0, character: 68 } })
    expect(secret.contents.value).toContain("not shown")
    const outline = await client.request<{ name: string; detail: string }[]>("textDocument/documentSymbol", uri)
    expect(outline.map((c) => [c.name, c.detail])).toEqual([["id", "1"], ["customer", '"Ada"'], ["status", "Shiped(…)"], ["key", ""]])

    const line = client.documents.get(uri)!.getText()
    expect((await client.complete(uri, `${line}{ |`)).sort((a, b) => (a.sortText! < b.sortText! ? -1 : 1)).map((c) => c.label)).toEqual(["id", "customer", "status", "key?"])
    expect(JSON.stringify(await client.complete(uri, `${line}{ key: |`))).not.toContain("hunter2")
    // Right after the colon, the space comes with it.
    expect((await client.complete(uri, `${line}{ status:|`, ":")).map((c) => (c.textEdit as TextEdit).newText)).toEqual([" Pending", " Shipped { tracking: $1 }"])
    // A space at the start of a line is indentation.
    expect(await client.complete(uri, `${line}{\n |`, " ")).toEqual([])
    expect(await client.complete(uri, `${line}{ id: 1, |`, " ")).toHaveLength(3)
  })

  it("a data file without one: suggestions, fixes, folding and outline", async () => {
    const uri = await client.open("home.haus", "[\n  { room: 'Hall', on: true },\n]\n")
    expect(await client.checked(uri)).toMatchObject([{ severity: 1, source: "haus" }])
    expect(client.inUse.get(uri)).toEqual({ uri })
    const actions = await client.request<CodeAction[]>("textDocument/codeAction", uri, { range: { start: client.at(uri, 12), end: client.at(uri, 12) }, context: { diagnostics: await client.checked(uri) } })
    expect(actions.map((a) => [a.title, a.isPreferred, a.diagnostics!.length])).toEqual([['Write it in "double quotes"', true, 1], ["Fix all JSON habits in this file (2 places)", false, 1]])
    const text = client.apply(uri, actions[1]!.edit!.changes![uri]!)
    expect(text).toBe('[\n  { room: "Hall", on: True },\n]\n')

    await client.change(uri, text)
    expect(await client.checked(uri)).toEqual([])
    expect(await client.request("textDocument/foldingRange", uri)).toEqual([{ startLine: 0, endLine: 1, kind: "region" }])
    expect(await client.request("textDocument/documentSymbol", uri)).toMatchObject([{ name: "[0]", children: [{ name: "[0]", children: [{ name: "room" }, { name: "on" }] }] }])
    const [item] = await client.complete(uri, text.replace("]\n", "  |\n]\n"))
    expect(item).toMatchObject({ label: "{ room, on }", textEdit: { newText: '{ room: "$1", on: $2 }' } })

    await client.change(uri, "{\n  a: 1\n  \n}")
    expect(client.apply(uri, await client.request("textDocument/onTypeFormatting", uri, { position: { line: 2, character: 2 }, ch: "\n", options: { tabSize: 2, insertSpaces: true } }))).toBe("{\n  a: 1,\n  \n}")
    await client.change(uri, "{ a: 1 }")
    expect(await client.connection.sendRequest(PRINT, { uri, style: "minimised" })).toBe("{a:1}\n")
    expect(await client.connection.sendRequest(INFER_SCHEMA, { uri })).toMatchObject({ schema: expect.stringContaining("a: Int"), problems: [], more: 0 })
  })

  it("a schema that is changed, broken, and gone", async () => {
    const data = await client.open("late.haus", "{ n: 1 }")
    await client.checked(data)
    expect(client.inUse.get(data)).toEqual({ uri: data })
    // Made on disk: the client tells the server.
    writeFileSync(join(dir, "late.schema.haus"), "type Root = Late\ntype Late = { n: String }")
    client.diagnostics.delete(data)
    await client.connection.sendNotification("workspace/didChangeWatchedFiles", { changes: [{ uri: uriOf("late.schema.haus"), type: 1 }] })
    expect(await client.checked(data)).toMatchObject([{ severity: 1 }])
    expect(client.inUse.get(data)!.schema).toMatchObject({ type: "Late" })
    // Changed in the editor, unsaved.
    client.diagnostics.delete(data)
    const schema = await client.open("late.schema.haus", "type Root = { n: Date }")
    expect(await client.checked(data)).toMatchObject([{ message: expect.stringContaining("late.schema.haus: ") }])
    expect(client.inUse.get(data)!.schema!.problem).toContain("Date")
    const [missing] = await client.checked(schema)
    const actions = await client.request<CodeAction[]>("textDocument/codeAction", schema, { range: missing!.range, context: { diagnostics: [missing] } })
    expect(actions.map((a) => a.title)).toEqual(["Import Date from std/time"])
    expect(await client.request("textDocument/hover", schema, { position: missing!.range.start })).toMatchObject({ contents: { value: expect.stringContaining("std/time") } })
    // The unreadable schema says nothing about secrets, so the file's values are not offered.
    expect(await client.complete(data, "[{ n: 1 }, { n: |")).toEqual([])
    // Nor shown by a hover or in the outline.
    await client.change(data, '{ n: "hunter2" }')
    await client.checked(data)
    expect(await client.request("textDocument/hover", data, { position: { line: 0, character: 8 } })).toBeNull()
    expect(await client.request("textDocument/documentSymbol", data)).toMatchObject([{ name: "n", detail: "" }])
  })

  it("the unsaved text of a schema whose URI the editor writes in its own way", async () => {
    writeFileSync(join(dir, "odd.schema.haus"), "type Root = { n: Int }")
    const encoded = (name: string) => name.replace("odd", "%6fdd")
    const data = await client.open("odd.haus", "{ n: 1 }", encoded)
    expect(await client.checked(data)).toEqual([])
    client.diagnostics.delete(data)
    await client.open("odd.schema.haus", "type Root = { n: String }", encoded)
    expect(await client.checked(data)).toMatchObject([{ severity: 1 }])
  })

  it("keeps a schema's imports inside the root of the settings", async () => {
    writeFileSync(join(dir, "shared.schema.haus"), "type Shared = { a: Int }")
    const text = "import ./shared (Shared)\ntype Root = Shared"
    writeFileSync(join(dir, "uses.schema.haus"), text)
    const uri = await client.open("uses.schema.haus", text)
    expect(await client.checked(uri)).toEqual([])
    client.diagnostics.delete(uri)
    await client.connection.sendNotification(SETTINGS, { [dir]: { packages: [join(dir, "none")], root: dir } })
    expect(await client.checked(uri)).toMatchObject([{ message: expect.stringContaining("haus.packages: ") }])
    client.diagnostics.delete(uri)
    await client.connection.sendNotification(SETTINGS, { [dir]: { packages: [], root: dir } })
    expect(await client.checked(uri)).toEqual([])
  })

  it("a schema chosen for a file, until it is cleared", async () => {
    const { connection } = client
    await connection.sendNotification(SETTINGS, { [dir]: { packages: [], root: dir, search: true } })
    const uri = await client.open("invoice.haus", '{ id: 7, customer: "Ada", status: Pending, key: "hunter2" }')
    await client.checked(uri)
    const types = await connection.sendRequest<TypesResult>(TYPES, { uri })
    expect(types.types.slice(0, 2).map((t) => [t.type, t.fit])).toEqual([["Stream Order", "fits"], ["Order", "fits"]])
    const order = types.types[1]!
    expect(order).toMatchObject({ place: "order.schema.haus", newFile: uriOf("order.haus") })
    expect(types.types.some((t) => t.type === "Money" && t.fit === "other")).toBe(true)

    client.diagnostics.delete(uri)
    await connection.sendRequest(CHOOSE, { uri, ref: order.ref })
    expect(await client.checked(uri)).toEqual([])
    expect(client.inUse.get(uri)).toEqual({ uri, schema: { type: "Order", file: "order.schema.haus", uri: uriOf("order.schema.haus"), chosen: true } })
    // Checked and helped as with a schema next to it, its secrets too.
    expect((await client.complete(uri, "{ id: 7, status: |")).map((c) => c.label)).toEqual(["Pending", "Shipped {…}"])
    await client.change(uri, '{ id: 7, customer: 1, status: Pending, key: "hunter2" }')
    expect(await client.checked(uri)).toMatchObject([{ severity: 1, source: "haus (order.schema.haus)" }])
    expect(JSON.stringify(await client.request("textDocument/documentSymbol", uri))).not.toContain("hunter2")

    client.diagnostics.delete(uri)
    await connection.sendRequest(CHOOSE, { uri, ref: { from: "@haus-fmt/money", type: "Money" } })
    expect(await client.checked(uri)).toMatchObject([{ source: "haus (@haus-fmt/money)" }])
    expect(client.inUse.get(uri)!.schema).toEqual({ type: "Money", file: "@haus-fmt/money", chosen: true })

    await connection.sendRequest(CHOOSE, { uri, ref: null })
    expect(client.inUse.get(uri)).toEqual({ uri })
  })

  it("a schema next to the file comes before a chosen one", async () => {
    const uri = await client.open("order-2.haus", "{ n: 1 }")
    writeFileSync(join(dir, "order-2.schema.haus"), "type Root = { n: Int }")
    await client.connection.sendRequest(CHOOSE, { uri, ref: { from: uriOf("order.schema.haus"), type: "Order" } })
    expect(client.inUse.get(uri)!.schema).toEqual({ type: "Root", file: "order-2.schema.haus", uri: uriOf("order-2.schema.haus") })
  })

  it("a new file from a type, and JSON as haus", async () => {
    const ref = { from: uriOf("order.schema.haus"), type: "Order" }
    expect(await client.connection.sendRequest<NewFileResult>(NEW_FILE, { ref })).toEqual({ text: '{\n  id: 0,\n  customer: "",\n  status: Pending,\n}\n' })
    expect(await client.connection.sendRequest<NewFileResult>(NEW_FILE, { ref: { ...ref, from: uriOf("late.schema.haus") } })).toBeNull()
    const uri = await client.open("order-3.haus", "")
    const range = { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }
    const json = '{"id": "7", "customer": "Ada", "status": {"_tag": "Pending"}}'
    expect((await client.connection.sendRequest<FromJsonResult>(FROM_JSON, { uri, range, json }))!.text).toContain('id: "7"')
    await client.connection.sendRequest(CHOOSE, { uri, ref })
    expect(await client.connection.sendRequest<FromJsonResult>(FROM_JSON, { uri, range, json })).toEqual({ text: '{\n  id: 7,\n  customer: "Ada",\n  status: Pending,\n}', type: "Order" })
    expect(await client.connection.sendRequest<FromJsonResult>(FROM_JSON, { uri, range, json: "hunter2" })).toBeNull()
  })

  it("JSON pasted as plain data, and again as the type chosen then", async () => {
    const demo = join(import.meta.dirname, "demo")
    writeFileSync(join(dir, "shop.schema.haus"), readFileSync(join(demo, "shop.schema.haus")))
    const json = readFileSync(join(demo, "order.json"), "utf8")
    const uri = await client.open("pasted.haus", "")
    const start = { line: 0, character: 0 }
    const plain = (await client.connection.sendRequest<FromJsonResult>(FROM_JSON, { uri, range: { start, end: start }, json }))!
    expect(plain.text).toContain('_tag: "Email"')
    expect(plain).toEqual({ text: plain.text })
    await client.change(uri, plain.text)
    const { types } = await client.connection.sendRequest<TypesResult>(TYPES, { uri })
    await client.connection.sendRequest(CHOOSE, { uri, ref: types.find((t) => t.type === "Order" && t.place === "shop.schema.haus")!.ref })
    const all = { start, end: client.at(uri, plain.text.length) }
    const order = (await client.connection.sendRequest<FromJsonResult>(FROM_JSON, { uri, range: all, json }))!
    expect(order).toEqual({ type: "Order", text: `{
  id: 8,
  customer: Email("alan@example.com"),
  placed: Date("2026-12-24"),
  total: Money(19.90, EUR),
  items: [Sku("SKU-0001")],
  status: Shipped {
    tracking: "PT-1",
  },
}` })
    await client.change(uri, order.text)
    expect(await client.checked(uri)).toEqual([])
    const wrong = json.replace('{ "_tag": "EUR" }', '"EUR"')
    expect(await client.connection.sendRequest<FromJsonResult>(FROM_JSON, { uri, range: all, json: wrong })).toMatchObject({ misfit: "Order", reason: 'expected an object with "_tag" at $.total.values[1]' })
  })

  it("answers while it looks at many types", async () => {
    for (let i = 0; i < 60; i++) writeFileSync(join(dir, `many-${i}.schema.haus`), `type Many${i} = { items: Array { id: Int, name: String, extra${i}?: Int } }`)
    const item = '{ id: 1, name: "a name of some length" }, '
    const uri = await client.open("many.haus", `{ items: [${item.repeat(20_000)}] }`)
    await client.checked(uri)
    const types = client.connection.sendRequest<TypesResult>(TYPES, { uri })
    let answered = false
    void types.then(() => (answered = true))
    await client.connection.sendRequest(PRINT, { uri: "file:///none.haus", style: "pretty" })
    expect(answered).toBe(false)
    expect((await types).types.filter((t) => t.fit === "fits").length + (await types).types.filter((t) => t.fit === "unchecked").length).toBeGreaterThanOrEqual(60)
  })

  it("ends when it is told to", async () => {
    expect(await client.stop()).toBe(0)
  })

  it("answers a client that moves the cursor itself, over IPC", async () => {
    const own = await Client.start({ typing: true }, true)
    try {
      expect(own.capabilities.documentOnTypeFormattingProvider).toBeUndefined()
      const uri = await own.client.open("typed.haus", '{\n  note: """"""\n}')
      const typed = { uri, version: 1, position: { line: 1, character: 11 }, character: '"', indent: "  " }
      expect(await own.client.connection.sendRequest<TypedResult>(TYPED, typed)).toEqual({
        edits: [{ range: { start: { line: 1, character: 11 }, end: { line: 1, character: 14 } }, newText: '\n    \n    """,' }],
        cursor: { line: 2, character: 4 },
      })
      // For a text that isn't there any more.
      expect(await own.client.connection.sendRequest<TypedResult>(TYPED, { ...typed, version: 0 })).toBeNull()
      expect(await own.client.stop()).toBe(0)
    } finally {
      own.client.process.kill("SIGKILL")
    }
  })

  it("looks for schemas only when it is asked for the types", async () => {
    // A folder of its own, and a server that writes down every directory it lists and every file it opens.
    const folder = join(dir, "quiet")
    const log = join(dir, "opened.txt")
    mkdirSync(join(folder, "deep"), { recursive: true })
    writeFileSync(join(folder, "deep/other.schema.haus"), "type Other = { a: Int }")
    writeFileSync(join(folder, "beside.schema.haus"), "type Root = { a: Int }")
    writeFileSync(log, "")
    const opened = () => [...new Set(readFileSync(log, "utf8").split("\n").filter((p) => p.startsWith(folder)).map((p) => p.slice(folder.length)))].sort()
    const { client: own } = await Client.start(undefined, false, { nodeArgs: ["--import", pathToFileURL(join(import.meta.dirname, "record-files.mjs")).toString()], env: { OPENED: log } })
    try {
      await own.connection.sendNotification(SETTINGS, { [folder]: { packages: [], root: folder, search: true } })
      const start = { line: 0, character: 0 }
      const use = async (uri: string) => {
        await own.checked(uri)
        for (const text of ["{ a: 1, b: | }", "{ a: 1, | }"]) await own.complete(uri, text)
        await own.change(uri, "{ a: 1 }")
        await own.connection.sendNotification("textDocument/didSave", { textDocument: { uri } })
        await own.checked(uri)
        for (const method of ["textDocument/documentSymbol", "textDocument/foldingRange"]) await own.request(method, uri)
        await own.request("textDocument/hover", uri, { position: { line: 0, character: 3 } })
        await own.request("textDocument/formatting", uri, { options: { tabSize: 2, insertSpaces: true } })
        await own.request("textDocument/codeAction", uri, { range: { start, end: start }, context: { diagnostics: [] } })
        // What the paste menu and the paste command ask for.
        for (const offer of [true, false]) await own.connection.sendRequest(FROM_JSON, { uri, range: { start, end: start }, json: '{"a": true}', offer })
      }
      const alone = await own.open("quiet/alone.haus", "{ a: 1 }")
      await use(alone)
      expect(opened()).toEqual([])
      await use(await own.open("quiet/beside.haus", "{ a: 1 }"))
      // The directory only for how the schema's name is spelled.
      expect(opened()).toEqual(["", "/beside.schema.haus"])
      await own.connection.sendRequest(TYPES, { uri: alone })
      expect(opened()).toEqual(["", "/beside.schema.haus", "/deep", "/deep/other.schema.haus"])
    } finally {
      own.process.kill("SIGKILL")
    }
  })
})
