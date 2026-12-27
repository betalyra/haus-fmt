/** `Schema.declarations`: a TypeScript module of a schema's types and handles, written to a file, type-checked and used without a cast. */
import { mkdtempSync, rmdirSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import ts from "typescript"
import { afterAll, beforeAll, describe, expect, it } from "vitest"
import { Result, Schema, Sources, type HausError, type StreamType, type Type } from "../src/haus.js"

const ok = <A>(r: Result<A, HausError>): A => {
  if (r._tag === "Failure") throw r.failure
  return r.success
}

const SCHEMA = `import std/time (Instant)
import @haus-fmt/money (Money)
// An order.
type Order = closed { id: Int, placed: Instant, total: Money, note?: Maybe String, status: Status }
type Status = < Open | Shipped { tracking: String } >
type List a = Array a
type Log = Stream Order
`
/** What a program does with the module: it must type-check, the line after each @ts-expect-error not. */
const USE = (haus: string) => `import { Codec, Result, Schema, StdTime, type HausError } from ${JSON.stringify(haus)}
import { Log, Order } from "./order.types.js"
export const use = (schema: Schema) => {
  const order: Result<Order, HausError> = Schema.decode(schema, Order)("…")
  const log: Result<readonly Order[], HausError> = Schema.decode(schema, Log)("…")
  const id: bigint | undefined = Result.isSuccess(order) ? order.success.id : undefined
  const text: Result<string, HausError> = Schema.stringify(schema, Order, {} as Order)
  // @ts-expect-error a field of another type
  const no: string | undefined = Result.isSuccess(order) ? order.success.id : undefined
  const dates = Schema.withCodec(schema, Codec.make(StdTime.Instant, { decode: (s) => Result.succeed(new Date(s)), encode: () => Result.fail("no") }))
  const placed: Date | undefined = Result.isSuccess(dates) ? Result.match(Schema.decode(dates.success, Order, "…"), { onSuccess: (o) => o.placed, onFailure: () => undefined }) : undefined
  return { order, log, id, text, no, placed }
}
`

describe("Schema.declarations", () => {
  const dir = mkdtempSync(join(tmpdir(), "haus-declarations-"))
  const haus = join(import.meta.dirname, "../src/haus.js")
  const schema = ok(Schema.compile(ok(Sources.make("order.schema.haus", { "order.schema.haus": SCHEMA }))))
  beforeAll(() => {
    writeFileSync(join(dir, "package.json"), `{ "type": "module" }`)
    writeFileSync(join(dir, "order.types.ts"), ok(Schema.declarations(schema, { haus })))
    writeFileSync(join(dir, "use.ts"), USE(haus))
  })
  afterAll(() => {
    for (const file of ["package.json", "order.types.ts", "use.ts"]) rmSync(join(dir, file))
    rmdirSync(dir)
  })

  it("type-checks, the handles typed at the use", () => {
    const program = ts.createProgram([join(dir, "use.ts")], {
      target: ts.ScriptTarget.ES2022, lib: ["lib.es2022.d.ts", "lib.dom.d.ts"], module: ts.ModuleKind.NodeNext, moduleResolution: ts.ModuleResolutionKind.NodeNext, strict: true,
      exactOptionalPropertyTypes: true, noUncheckedIndexedAccess: true, verbatimModuleSyntax: true, isolatedModules: true, skipLibCheck: true, noEmit: true, types: [],
    })
    // The files made here; the package's own are checked by its build (with its types).
    const problems = ts.getPreEmitDiagnostics(program).filter((d) => d.file?.fileName.includes("haus-declarations-") !== false)
    expect(problems.map((d) => `${d.file?.fileName}: ${ts.flattenDiagnosticMessageText(d.messageText, "\n")}`)).toEqual([])
  }, 60_000)

  it("runs: its handles are the schema's", async () => {
    const module = (await import(/* @vite-ignore */ join(dir, "order.types.ts"))) as { readonly Order: Type; readonly Log: StreamType }
    expect(Object.keys(module).sort()).toEqual(["Log", "Order", "Status"])
    expect(module.Order).toEqual(schema.types["Order"])
    expect(module.Log).toEqual(schema.streams["Log"])
    const text = `{ id: 7, placed: Instant("2026-12-27T10:00:00Z"), total: Money(1, EUR), status: Open }`
    expect(ok(Schema.decode(schema, module.Order, text))).toMatchObject({ id: 7n, status: { _tag: "Open" } })
    expect(ok(Schema.decode(schema, module.Log, `${text},\n${text}`))).toHaveLength(2)
  })

  it("imports the package by its name, and gives its own limit as a Result", () => {
    expect(ok(Schema.declarations(schema))).toMatch(/^import \* as h\$ from "@haus-fmt\/haus";\n/)
    const long = `type R = { "${"k".repeat(200_000)}": Int }\n` + Array.from({ length: 1000 }, (_, i) => `type S${i} = { ...R }\n`).join("")
    const r = Schema.declarations(ok(Schema.compile(ok(Sources.make("a.schema.haus", { "a.schema.haus": long })))))
    expect(r._tag === "Failure" && r.failure.message).toMatch(/would be too long/)
  })
})
