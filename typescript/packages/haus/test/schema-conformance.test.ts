/** The schema conformance suite (test-suite/schema, spec §14, §15). */
import { describe, expect, it } from "@effect/vitest"
import { readdirSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { canonical, compileSchemaFile, errorCode, formatPath, HausSchemaFileError, parseAll, withoutAttributes, type Value } from "../src/index.js"
import * as h from "../src/schema.js"
import { checkHides, checkSecrets } from "./secrets.js"

const DIR = join(import.meta.dirname, "../../../../test-suite/schema")

interface Case {
  readonly ok: boolean
  readonly type: string
  readonly input: Value
  readonly output: Value
  /** For `Err`: the error code (spec §17). */
  readonly code: string | undefined
  /** For `Err`: the place of the error (spec §15), as text: `$.items[2].price`. */
  readonly path: string | undefined
  /** For `Ok`: the places of the secrets in the decoded value (spec §15, "Encoding a secret"). */
  readonly secrets: readonly string[]
  /** For `Err`: what no part of the error may show. */
  readonly hides: readonly string[]
  readonly name: string
}

const strings = (v: Value | undefined): readonly string[] => (v?.kind === "array" ? v.items.map((s) => (s.kind === "string" ? s.value : "")) : [])

/** The cases of one file: `Ok { type, input, output?, secrets? }` and `Err { type, input, code, path }`. */
export const schemaCases = (text: string): Case[] =>
  parseAll(text).map((v) => {
    if (v.kind !== "variant" || (v.tag !== "Ok" && v.tag !== "Err") || v.args[0]?.kind !== "record") throw new Error(`not a case: ${canonical(v)}`)
    const f = v.args[0].fields
    const type = f.get("type")
    const input = f.get("input")
    if (type?.kind !== "string" || input === undefined) throw new Error(`not a case: ${canonical(v)}`)
    const code = f.get("code")
    const path = f.get("path")
    if (v.tag === "Err" && code?.kind !== "string") throw new Error(`an Err case without a code: ${canonical(v)}`)
    if (v.tag === "Err" && path?.kind !== "string") throw new Error(`an Err case without a path: ${canonical(v)}`)
    return {
      ok: v.tag === "Ok", type: type.value, input, output: f.get("output") ?? input,
      code: code?.kind === "string" ? code.value : undefined, path: path?.kind === "string" ? path.value : undefined,
      secrets: strings(f.get("secrets")),
      hides: strings(f.get("hides")),
      name: `${v.tag} ${type.value} ${canonical(input)}`,
    }
  })


const suites = readdirSync(DIR).filter((f) => f.endsWith(".schema.haus")).map((f) => f.replace(".schema.haus", ""))

const run = (schemas: Readonly<Record<string, h.Schema<unknown>>>, c: Case) => {
  const schema = schemas[c.type]
  if (!schema) throw new Error(`no type ${c.type}`)
  if (c.ok) {
    const decoded = h.decode(schema, c.input)
    expect(canonical(h.encode(schema, decoded, { revealSecrets: true }))).toBe(canonical(c.output))
    checkSecrets(() => canonical(h.encode(schema, decoded)), c.secrets, () => canonical(h.encode(schema, decoded, { revealSecrets: true })))
  } else {
    try {
      h.decode(schema, c.input)
      expect.unreachable("expected decode to fail")
    } catch (e) {
      expect(e instanceof h.HausDecodeError || e instanceof h.HausRuleRejectedError, String(e)).toBe(true)
      expect(errorCode(e)).toBe(c.code)
      expect((e instanceof h.HausDecodeError || e instanceof h.HausRuleRejectedError) && formatPath(e.path), String(e)).toBe(c.path)
      checkHides(e, c.hides)
    }
  }
}

describe.each(suites)("%s", (suite) => {
  const text = readFileSync(join(DIR, `${suite}.schema.haus`), "utf8")
  const cases = schemaCases(readFileSync(join(DIR, `${suite}.cases.haus`), "utf8"))
  const { schemas } = compileSchemaFile(text)
  it.each(cases)("$name", (c) => run(schemas, c))

  // Attributes don't matter (spec §15): the same results without them. Only
  // files that have attributes; for the others the text is the same.
  const stripped = withoutAttributes(text)
  if (stripped !== text) {
    describe("without attributes", () => {
      const plain = compileSchemaFile(stripped).schemas
      it("has no attributes left", () => expect(withoutAttributes(stripped)).toBe(stripped))
      it.each(cases)("$name", (c) => run(plain, c))
    })
  }
})

const INVALID = join(DIR, "invalid")
const invalid = readdirSync(INVALID).filter((f) => f.endsWith(".schema.haus"))

describe("invalid", () => {
  it.each(invalid)("%s is rejected with the code in NAME.error", (file) => {
    const want = readFileSync(join(INVALID, file.replace(/\.schema\.haus$/, ".error")), "utf8").trim()
    // Read as a file is: invalid UTF-8 is the decoder's error (code invalid-utf8), before parsing.
    const compile = () => compileSchemaFile(new TextDecoder("utf-8", { fatal: true }).decode(readFileSync(join(INVALID, file))))
    expect(compile).toThrow(want === "invalid-utf8" ? TypeError : HausSchemaFileError)
    try {
      compile()
    } catch (e) {
      expect(errorCode(e)).toBe(want)
    }
  })
})
