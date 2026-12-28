/**
 * A session with the built server (`pnpm build`) over standard input and
 * output, as an editor runs it. SERVER runs another one, such as the VS Code
 * extension's bundle (editors/vscode/dist/server.js).
 */
import { fork, spawn, type ChildProcess } from "node:child_process"
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { pathToFileURL } from "node:url"
import { afterAll, beforeAll, describe, expect, it } from "vitest"
import { createProtocolConnection, IPCMessageReader, IPCMessageWriter, StreamMessageReader, StreamMessageWriter, type CodeAction, type CompletionItem, type Diagnostic, type InitializeResult, type ProtocolConnection, type TextEdit } from "vscode-languageserver/node"
import { TextDocument } from "vscode-languageserver-textdocument"
import { INFER_SCHEMA, NOT_IN_SCHEMA, PRINT, SCHEMA_IN_USE, SETTINGS, TYPED, type SchemaInUse, type TypedResult } from "../src/protocol.js"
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
  static async start(initializationOptions?: object, ipc = false): Promise<{ client: Client; capabilities: InitializeResult["capabilities"] }> {
    const execArgv = ["--max-old-space-size=1024"]
    const process = ipc ? fork(main, ["--node-ipc"], { execArgv }) : spawn(globalThis.process.execPath, [...execArgv, main, "--stdio"], { stdio: ["pipe", "pipe", "inherit"] })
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
})
