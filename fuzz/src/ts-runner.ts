/**
 * The TypeScript binding as a separate program, in the runner protocol of
 * fuzz/README.md. The differential fuzzers run TypeScript in their own
 * process; the timing suite (timing.ts) runs every binding as a program of
 * its own, to time it and watch its memory, so it runs TypeScript through this.
 *
 *   ts-runner.ts [--stream | --canonical] DIR N
 *   ts-runner.ts --stream-stdin         one stream from standard input, its values dropped: `ok COUNT` (--flat)
 *
 * and the modes of the scaling matrix, which print what the other bindings'
 * runners print:
 *
 *   ts-runner.ts --format STYLE --indent N --width N DIR N
 *   ts-runner.ts --schema-check FILE | --imports FILE | --all-errors FILE | --json MODE FILE | --build FILE
 *   ts-runner.ts --plain DIR N          `parsePlain`: `ok`, or `err LINE COLUMN CODE REASON`
 *   ts-runner.ts --declarations FILE    `schemaDeclarations` of schema files (lines `HEX`): `ok`, or as --schema-check
 */
import { readFileSync } from "node:fs"
import { join } from "node:path"
import * as H from "../../typescript/packages/haus/dist/index.js"

const args = process.argv.slice(2)
const root = new URL("../..", import.meta.url).pathname

const errLine = (e: { line?: number; column?: number; code?: string; reason?: string; message: string }): string =>
  `err ${e.line ?? 0} ${e.column ?? 0} ${e.code ?? "unknown"} ${(e.reason ?? e.message).replace(/\n/g, " ")}`

/** `f`'s line; an error with a code (spec §17) is a result, any other a crash. */
const attempt = (f: () => string, err: (e: any) => string = errLine): string => {
  try {
    return f()
  } catch (e) {
    if (typeof (e as { code?: unknown }).code === "string") return err(e)
    throw e
  }
}

const unhex = (h: string): string => Buffer.from(h, "hex").toString("utf8")
const linesOf = (file: string): string[] => readFileSync(file, "utf8").split("\n").filter((l) => l !== "")
const documents = (dir: string, n: string): Uint8Array[] => Array.from({ length: Number(n) }, (_, i) => new Uint8Array(readFileSync(join(dir, `${String(i).padStart(5, "0")}.haus`))))
const print = (lines: readonly string[]) => {
  for (const l of lines) process.stdout.write(l + "\n")
}

/** The schema file a SUITE names: a path from test-suite/schema (README, "The line formats"). */
const suite = (name: string): string => readFileSync(join(root, "test-suite/schema", `${name}.schema.haus`), "utf8")

const mode = args[0]
if (args.length === 1 && mode === "--stream-stdin") {
  let count = 0
  try {
    for await (const _ of H.parseStream(process.stdin)) count++
    print([`ok ${count}`])
  } catch (e) {
    if (e instanceof H.HausSyntaxError) print([errLine(e)])
    else if (e instanceof TypeError) print(["err 0 0 invalid-utf8 invalid UTF-8"])
    else throw e
  }
} else if (mode === "--schema-check") {
  print(linesOf(args[1]!).map((l) => attempt(() => (H.compileSchemaFile(unhex(l)), "ok"))))
} else if (mode === "--declarations") {
  print(linesOf(args[1]!).map((l) => attempt(() => (H.schemaDeclarations(H.parseSchemaFile(unhex(l))), "ok"))))
} else if (mode === "--imports") {
  const { nodeFiles } = await import("../../typescript/packages/haus/dist/node.js")
  const one = (l: string): string => {
    const [entry, top] = l.split(" ") as [string, string]
    const { text, options } = H.schemaFileAt(unhex(entry), nodeFiles, { packages: [], folders: [], ...(top === "-" ? {} : { root: unhex(top) }) })
    H.compileSchemaFile(text, options)
    return "ok"
  }
  print(linesOf(args[1]!).map((l) => attempt(() => one(l), (e) => `err ${e.code}`)))
} else if (mode === "--all-errors") {
  const one = (l: string): string => {
    const [name, type, which, data] = l.split(" ") as [string, string, string, string]
    const { issues } = H.checkText(H.parseSchemaFile(suite(name)), type, unhex(data), { first: which === "first" })
    // As the other runners print them: an issue without a path is an error of the text.
    return `ok ${JSON.stringify(issues.map((i) => ({ kind: i.path === undefined ? "syntax" : i.severity, code: i.code, place: i.path ?? "", line: i.path === undefined ? i.line : 0, column: i.path === undefined ? i.column : 0 })))}`
  }
  print(linesOf(args[1]!).map(one))
} else if (mode === "--json") {
  const { typescriptRunner } = await import("./json-runners.ts")
  const [json, file] = [args[1] as "write" | "haus-json-read", args[2]!]
  const cases = linesOf(file).map((l) => {
    const [name, type, data] = json === "write" ? (l.split(" ") as [string, string, string]) : ["", "", l]
    return { mode: json, suite: name, type, text: unhex(data) }
  })
  const texts = new Map(cases.filter((c) => c.suite !== "").map((c) => [c.suite, suite(c.suite)]))
  print(typescriptRunner(texts).run(json, file, cases).map((r) => (r.kind === "ok" ? `ok ${r.text}` : r.kind === "err" ? `err ${r.place ?? "$"} ${r.code ?? "-"} ${r.reason}` : `crash ${r.reason}`)))
} else if (mode === "--build") {
  const { tsOne } = await import("./build.ts")
  for (const l of linesOf(args[1]!)) print([await tsOne(l)])
} else if (mode === "--plain") {
  print(documents(args[1]!, args[2]!).map((d) => attempt(() => (H.parsePlain(Buffer.from(d).toString("utf8")), "ok"))))
} else if (mode === "--format") {
  const option = (name: string, otherwise: number): number => (args.includes(name) ? Number(args[args.indexOf(name) + 1]) : otherwise)
  const options = { style: args[1] as "pretty" | "compact" | "minimised", indent: option("--indent", 2), width: option("--width", 80) }
  const [dir, n] = args.slice(-2) as [string, string]
  print(
    documents(dir, n).map((d) =>
      attempt(() => {
        const text = Buffer.from(d).toString("utf8")
        const doc = H.parseDocument(text)
        return `ok ${JSON.stringify(H.format(doc.values, { ...options, source: text, comments: doc.comments }))}`
      }),
    ),
  )
} else {
  const { canonicalRunners, runners } = await import("./runners.ts")
  const [dir, n] = args.slice(-2)
  if (dir === undefined || n === undefined) throw new Error("usage: ts-runner.ts [MODE …] DIR N | MODE FILE | --stream-stdin (the head of this file)")
  const table = args.includes("--canonical") ? canonicalRunners : runners
  const name = args.includes("--stream") ? "ts-stream" : "typescript"
  const runner = table.find((r) => r.name === name)!
  print(runner.run(dir, documents(dir, n)).map((r) => (r.ok ? `ok ${r.json}` : errLine({ ...r, message: r.reason }))))
}
