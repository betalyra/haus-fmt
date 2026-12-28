/**
 * Every feature at every position of the suite's files and the examples, as
 * they are, cut off there, and changed at random: nothing throws, every edit
 * is one that can be applied, and no change makes a valid file invalid or
 * another value. The random changes are the same in every run; SEED gives others.
 */
import { readdirSync, readFileSync } from "node:fs"
import { join, relative } from "node:path"
import { canonical, checkText, contextOf, format, hoverAt, hoverMarkdown, parseAll, parseDocument, suggestAt, type Value } from "@haus-fmt/haus/internal"
import { describe, expect, it } from "vitest"
import { afterEnter, afterQuote, applyEdits, checkDataFile, checkSchemaFile, fitOf, fixAll, foldsOf, fromJson, habits, newFile, outlineOf, outlineOfSchema, sampleOf, schemaHoverAt, spelling, type Edit } from "../src/index.js"
import { compileAlone, type Compiled } from "../src/schemas.js"

const root = join(import.meta.dirname, "../../../..")
/** Larger files are looked at in as many places as this, spread over them (POSITIONS=100000: everywhere). */
const POSITIONS = Number(process.env["POSITIONS"] ?? 400)
/** Random changes of each file. */
const MUTANTS = Number(process.env["MUTANTS"] ?? 4)

interface File {
  readonly name: string
  readonly text: string
  readonly language: "haus" | "haus-schema"
}

const files: File[] = ["test-suite", "examples"].flatMap((dir) =>
  readdirSync(join(root, dir), { recursive: true, withFileTypes: true }).flatMap((e): File[] => {
    const path = join(e.parentPath, e.name)
    if (!e.isFile() || !e.name.endsWith(".haus") || path.includes("node_modules")) return []
    return [{ name: relative(root, path), text: readFileSync(path, "utf8"), language: e.name.endsWith("schema.haus") ? "haus-schema" : "haus" }]
  }))

/** Pseudo-random numbers (mulberry32). Each file has a seed of its own, so a new file changes nothing for the others. */
let seed = 0
const seedFor = (file: File): void => {
  seed = Number(process.env["SEED"] ?? 1)
  for (const c of file.name) seed = Math.imul(seed, 31) + c.charCodeAt(0)
}
const next = (): number => {
  seed = (seed + 0x6d2b79f5) | 0
  let t = Math.imul(seed ^ (seed >>> 15), 1 | seed)
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296
}
const below = (n: number) => Math.floor(next() * n)

const PIECES = ["{", "}", "[", "]", "(", ")", "<", ">", ",", ":", "=", '"', '"""', "'", "x\"", "//", "/*", "*/", "\n", "\r\n", "\\", "$1", "}$", "true", "null", "Tag", "key: ", "Date(\"", "\u202e", "\ud800", "0x", "-", "import std/time (Date)"]

/** `text` with one to three small changes. */
const mutated = (text: string): string => {
  for (let n = 1 + below(3); n > 0; n--) {
    const at = below(text.length + 1)
    const to = Math.min(text.length, at + 1 + below(12))
    const kind = below(4)
    text = kind === 0 ? text.slice(0, at) + text.slice(to)
      : kind === 1 ? text.slice(0, at) + PIECES[below(PIECES.length)]! + text.slice(at)
      : kind === 2 ? text.slice(0, to) + text.slice(at, to) + text.slice(to)
      : text.slice(0, at) + PIECES[below(PIECES.length)]! + text.slice(to)
  }
  return text
}

const valuesOf = (text: string): string | undefined => {
  try {
    return parseAll(text).map(canonical).join(",")
  } catch {
    return undefined
  }
}

/** The text after `edits`, which must lie in it and not overlap. */
const applied = (text: string, edits: readonly Edit[]): string => {
  let end = 0
  for (const e of [...edits].sort((a, b) => a.start - b.start)) {
    if (e.start < end || e.end < e.start || e.end > text.length) throw new Error(`a bad edit: ${JSON.stringify(e)}`)
    end = e.end
  }
  return applyEdits(text, edits)
}

function* positions(text: string): Generator<number> {
  const step = Math.max(1, text.length / POSITIONS)
  for (let at = 0; at <= text.length; at += step) yield Math.floor(at)
}

/** JSON with what haus writes in another way. */
const JSON_TEXT = '{"ok": true, "Name": [null, "two\\nlines\\n\\n  of text"], "n": 1.50}'
const linkOf = (schema: Compiled) => ({ ...schema, path: "x.schema.haus", name: "x.schema.haus", type: "Root" })

/** The features that take a cursor, at `offset` of a text of any kind. */
function atCursor(text: string, offset: number, language: File["language"], schema?: Compiled): void {
  for (const typed of [afterEnter(text, offset, language), afterQuote(text, offset)]) {
    const changed = typed && applied(text, typed.edits)
    if (typed?.cursor !== undefined && typed.cursor > changed!.length) throw new Error("the cursor is outside the text")
  }
  if (language === "haus-schema") return void schemaHoverAt(text, offset, schema?.file)
  for (const c of suggestAt(text, offset, { schema: schema && { file: schema.file, type: "Root" } })) {
    if (c.start > offset || text.slice(c.start, offset).includes("\n")) throw new Error(`a bad range: ${JSON.stringify(c)}`)
  }
  fromJson(text, { start: offset, end: offset }, JSON_TEXT, schema && linkOf(schema))
}

/** The features on a whole text of any kind. */
function whole(text: string, language: File["language"], schema?: Compiled): void {
  const lines = text.split("\n").length
  for (const f of foldsOf(text, language)) if (f.end <= f.start || f.end >= lines) throw new Error(`a bad fold: ${JSON.stringify(f)}`)
  if (language === "haus-schema") {
    const { file } = checkSchemaFile(text, () => compileAlone(text))
    if (file) outlineOfSchema(file)
    return
  }
  const link = schema && linkOf(schema)
  const { parsed, report } = checkDataFile(text, link)
  const fixes = habits(text)
  for (const f of fixes) applied(text, f.edits)
  if (parsed) {
    expect(fixes).toEqual([])
    outlineOf(parsed.values)
    if (schema) for (const d of schema.file.definitions) if (d.params.length === 0) fitOf(sampleOf(parsed.values, 1000), { schema, name: d.name })
    const context = contextOf(parsed.values, link && { file: link.file, type: link.type })
    for (let i = 0; i < 20; i++) {
      const info = hoverAt(context, below(text.length + 1))
      if (info) hoverMarkdown(info)
    }
  } else {
    const all = fixAll(text, fixes)
    if (all) applied(text, all.edits)
  }
  if (report && link) {
    const errors = report.issues.filter((i) => i.severity === "error").length
    for (const i of report.issues.slice(0, 5)) {
      const fix = spelling(text, i, errors, (t) => checkDataFile(t, link).report!)
      if (fix && errors === 0) expect(checkDataFile(applied(text, fix.edits), link).report!.issues.filter((x) => x.severity === "error")).toEqual([])
    }
  }
}

/** The schema next to a data file, if there is one that compiles alone. */
const schemaOf = (file: File): Compiled | undefined => {
  const beside = files.find((f) => f.name === file.name.replace(/\.haus$/, ".schema.haus"))
  try {
    return beside && beside !== file ? compileAlone(beside.text) : undefined
  } catch {
    return undefined
  }
}

/** Runs `f`; what it throws names the text. */
const on = (file: File, text: string, offset: number | undefined, f: () => void): void => {
  try {
    f()
  } catch (e) {
    throw new Error(`${file.name}${offset === undefined ? "" : ` at ${offset}`}: ${(e as Error).message}\n${JSON.stringify(text.slice(0, 2000))}`, { cause: e })
  }
}

describe("everywhere", { timeout: 300_000 }, () => {
  it("finds the files", () => {
    expect(files.filter((f) => f.language === "haus").length).toBeGreaterThan(200)
    expect(files.filter((f) => f.language === "haus-schema").length).toBeGreaterThan(20)
    expect(files.filter((f) => schemaOf(f)).length).toBeGreaterThan(3)
  })

  it("at every position, and cut off there", () => {
    for (const file of files) {
      const schema = file.language === "haus" ? schemaOf(file) : undefined
      for (const at of positions(file.text)) {
        on(file, file.text, at, () => {
          atCursor(file.text, at, file.language, schema)
          atCursor(file.text.slice(0, at), at, file.language, schema)
        })
      }
    }
  })

  it("on whole files, cut and changed at random", () => {
    for (const file of files) {
      if (file.text.length > 50_000) continue
      seedFor(file)
      const schema = file.language === "haus" ? schemaOf(file) : undefined
      on(file, file.text, undefined, () => whole(file.text, file.language, schema))
      for (let i = 0; i < MUTANTS; i++) {
        const cut = file.text.slice(0, below(file.text.length + 1))
        on(file, cut, undefined, () => whole(cut, file.language, schema))
        const text = mutated(file.text)
        on(file, text, undefined, () => whole(text, file.language, schema))
        for (let j = 0; j < 20; j++) {
          const at = below(text.length + 1)
          on(file, text, at, () => atCursor(text, at, file.language, schema))
        }
      }
    }
  })

  it("typing Enter or a quote never breaks a valid file, or changes its values", () => {
    let changes = 0
    for (const file of files.filter((f) => f.language === "haus")) {
      for (const at of positions(file.text)) {
        for (const typed of ["\n", '"']) {
          const text = file.text.slice(0, at) + typed + file.text.slice(at)
          const change = typed === "\n" ? afterEnter(text, at + 1) : afterQuote(text, at + 1)
          if (change === undefined) continue
          const before = valuesOf(text)
          if (before === undefined) continue
          changes++
          on(file, text, at, () => expect(valuesOf(applied(text, change.edits))).toBe(before))
        }
      }
    }
    expect(changes).toBeGreaterThan(100)
  })

  it("pasting JSON in place of a value never breaks a valid file", () => {
    let pasted = 0
    for (const file of files.filter((f) => f.language === "haus" && f.text.length < 50_000)) {
      if (valuesOf(file.text) === undefined) continue
      seedFor(file)
      const schema = schemaOf(file)
      const inside = (v: Value): Value[] => [v, ...(v.kind === "array" ? v.items : v.kind === "record" ? [...v.fields.values()] : v.kind === "variant" ? v.args : []).flatMap(inside)]
      const all = parseDocument(file.text).values.flatMap(inside)
      for (let i = 0; i < 10 && all.length > 0; i++) {
        const { start, end } = all[below(all.length)]!
        const range = { start: start!, end: end! }
        const json = fromJson(file.text, range, JSON_TEXT, schema && linkOf(schema))!
        const text = applied(file.text, [{ ...range, newText: json.text }])
        // Near the limits of haus (depth, length) one more value can be too much.
        if (/test-suite.*(?:limit|deep|nest)/.test(file.name)) continue
        pasted++
        on(file, text, range.start, () => expect(valuesOf(text)).toContain('"two\\nlines\\n\\n  of text"'))
      }
    }
    expect(pasted).toBeGreaterThan(500)
  })

  it("JSON, as it is, cut and changed, is haus or nothing", () => {
    const texts = readdirSync(join(root, "test-suite"), { recursive: true, withFileTypes: true })
      .filter((e) => e.isFile() && /\.jsonl?$/.test(e.name)).map((e) => join(e.parentPath, e.name)).map((path) => ({ name: relative(root, path), text: readFileSync(path, "utf8"), language: "haus" as const })).filter((f) => f.text.length < 200_000)
    expect(texts.length).toBeGreaterThan(20)
    for (const file of texts) {
      seedFor(file)
      for (const text of [file.text, file.text.slice(0, below(file.text.length + 1)), mutated(file.text), mutated(file.text)]) {
        on(file, text, undefined, () => {
          const result = fromJson("", { start: 0, end: 0 }, text)
          if (result !== undefined) expect(valuesOf(result.text)).toBeDefined()
        })
      }
    }
  })

  it("a new file of any type is right, but for a secret's rule", () => {
    let made = 0
    for (const file of files.filter((f) => f.language === "haus-schema")) {
      let schema: Compiled
      try {
        schema = compileAlone(file.text)
      } catch {
        continue
      }
      for (const d of schema.file.definitions) {
        if (d.params.length > 0) continue
        on(file, d.name, undefined, () => {
          const text = newFile(schema.file, d.name)
          if (text === undefined) return
          made++
          expect(checkText(schema.schema, d.name, text).issues.filter((i) => i.severity === "error" && i.code !== "invalid-secret")).toEqual([])
        })
      }
    }
    expect(made).toBeGreaterThan(100)
  })

  it("formatting keeps the values", () => {
    for (const file of files.filter((f) => f.language === "haus")) {
      const before = valuesOf(file.text)
      if (before === undefined) continue
      const { values, comments } = parseDocument(file.text)
      expect(valuesOf(format(values, { source: file.text, comments }))).toBe(before)
    }
  })
})
