/**
 * The line and column of an error of a value read from text (spec §8, §17):
 * the ones @haus-fmt/haus gives (its test/text-places.test.ts holds them
 * against the checker).
 */
import { isValueDecodeError, parseSchemaFile, parseWithLocations, h, compileSchemaFile, type Value } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "@effect/vitest"
import { Effect, Schema, Stream } from "effect"
import { readdirSync, readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import * as Haus from "../src/index.js"
import { compileText, failureOf } from "./support.js"

const DIR = fileURLToPath(new URL("../../../../test-suite/schema/", import.meta.url))
type Placed = { readonly code: string; readonly place?: string; readonly line?: number; readonly column?: number }
const shown = (e: unknown): string => {
  const { code, place, line, column } = e as Placed
  return `${code} ${place} ${line}:${column}`
}

describe("as the core, on every case of test-suite/schema that doesn't decode", () => {
  it.each(readdirSync(DIR).filter((f) => f.endsWith(".cases.haus")).map((f) => f.replace(".cases.haus", "")))("%s", (suite) => {
    const text = readFileSync(`${DIR}${suite}.schema.haus`, "utf8")
    const core = compileSchemaFile(text)
    const { schemas } = Haus.fromSchema(Effect.runSync(Effect.map(Haus.Sources.make("main.schema.haus", { "main.schema.haus": text }).pipe(Effect.flatMap(Haus.compile)), (c) => c.compiled)))
    const source = readFileSync(`${DIR}${suite}.cases.haus`, "utf8")
    for (const c of parseWithLocations(source)) {
      if (c.kind !== "variant" || c.tag !== "Err") continue
      const fields = (c.args[0] as Extract<Value, { kind: "record" }>).fields
      const type = (fields.get("type") as Extract<Value, { kind: "string" }>).value
      const { start, end } = fields.get("input") as unknown as { readonly start: number; readonly end: number }
      const data = `// 😀\n ${source.slice(start, end)}`
      let want: { readonly line?: number; readonly column?: number } | undefined
      try {
        h.parse(core.schemas[type]!, data)
      } catch (e) {
        if (isValueDecodeError(e)) want = e
      }
      const got = failureOf(Haus.decode(schemas[type]!)(data)) as Placed
      expect([got.line, got.column], data).toEqual([want!.line, want!.column])
    }
  })
})

describe("the decoders that take a text", () => {
  const { schemas } = compileText(`import @haus-fmt/money (Money)
type Root = closed { id: Int, total?: Money, lines?: Array Line }
type Line = { qty: Int8 }`)
  const Root = schemas.Root!
  it("Haus.decode", () => {
    const at = (text: string) => shown(failureOf(Haus.decode(Root)(text)))
    expect(at(`{\n  id: 7.5 }`)).toBe("not-an-integer $.id 2:7")
    expect(at(`{ id: 7, lines: [{ qty: 300 }] }`)).toBe("out-of-range $.lines[0].qty 1:25")
    expect(at(`{ id: 7, lines: [{}] }`)).toBe("missing-field $.lines[0] 1:18")
    expect(at(`{ id: 7, "x y": 1 }`)).toBe(`unknown-field $["x y"] 1:10`)
    expect(at(`{ id: 7, total: Money(1, Eur) }`)).toBe("rule-rejected $.total[1] 1:26")
    expect(at(`1,\n2`)).toBe("not-one-value undefined 2:2")
  })
  it("Haus.fromJson", () => {
    expect(shown(failureOf(Haus.fromJson(Root)(`{"id": "7",\n "lines": [{"qty": 300}]}`)))).toBe("out-of-range $.lines[0].qty 2:20")
    expect(shown(failureOf(Haus.fromJson(Root)(`{"id": "7", "x": 1}`)))).toBe("unknown-field $.x 1:13")
  })
  it("a value and a stream's elements have none; the message never has one", async () => {
    expect(shown(await Effect.runPromise(Haus.decodeStream(Root)([`{ id: 7.5 },`]).pipe(Stream.runCollect, Effect.flip)))).toBe("not-an-integer $[0].id undefined:undefined")
    const e = failureOf(Haus.decode(Schema.Struct({ n: Schema.Int }))(`{ n: 1.5 }`))
    expect(e.message).toBe(`Expected an integer\n  at ["n"]`)
    expect(Haus.errorJson(e)).toMatchObject({ line: 1, column: 6, path: "$.n" })
  })
})

it("schema text of more than 1 MiB is file-too-large (spec §13.3)", () => {
  const schema = (bytes: number) => "type T = Int\n// ".padEnd(bytes, "x")
  const manifest = `{ name: "@acme/big", version: "1.0.0" }`
  for (const load of [
    (text: string) => Haus.Sources.make("a.schema.haus", { "a.schema.haus": text }).pipe(Effect.flatMap(Haus.compile)),
    (text: string) => Haus.Package.make({ manifest, schema: text }),
  ] as ReadonlyArray<(text: string) => Effect.Effect<unknown, Haus.HausCompileError>>) {
    Effect.runSync(load(schema(2 ** 20)))
    expect(failureOf(load(schema(2 ** 20 + 1))).code).toBe("file-too-large")
  }
  expect(() => parseSchemaFile(schema(2 ** 20 + 1))).toThrow("larger than 1 MiB")
})
