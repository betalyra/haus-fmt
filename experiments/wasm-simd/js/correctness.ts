/**
 * Correctness: every WebAssembly result against the TypeScript parser's, on
 * every corpus document and on the conformance suite (test-suite/), for
 * each of the three modules. Prints the differences (none expected) and
 * exits non-zero if there are any.
 *
 *   node js/correctness.ts
 */
import { readdirSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { canonical, compileSchemaFile, h, hash, HausSyntaxError, parse, parseAll, stringify, toHausJson, type Value } from "@haus-fmt/haus/internal"
import { encodePaths, type HausWasm, type WasmError } from "./haus-wasm.ts"
import { readCorpus, SOURCES } from "./corpus.ts"
import { hausGeometry, hausGeometryAll, hausGet, hausPaths, jsGeometry, jsGeometryAll, jsonGet, jsonPaths, loadVariant, looseOf, sameFloats, VARIANTS } from "./tasks.ts"

const MIN = { style: "minimised" } as const
const SUITE = join(import.meta.dirname, "..", "..", "..", "test-suite")

let differences = 0
const differ = (what: string): void => {
  differences++
  if (differences <= 40) console.log(`  DIFFERENT: ${what}`)
}

/** The same values: the same canonical forms, and the same text in source order (the minimised layout keeps key order). */
const same = (a: Value, b: Value): boolean => canonical(a) === canonical(b) && stringify(a, MIN) === stringify(b, MIN)

/** The TypeScript parser's error on `text` (code, line, column), or undefined. */
const tsError = (f: () => unknown): WasmError | undefined => {
  try {
    f()
    return undefined
  } catch (e) {
    if (e instanceof HausSyntaxError) return { code: e.code, line: e.line, column: e.column }
    throw e
  }
}

const sameError = (a: WasmError | undefined, b: WasmError | undefined): boolean =>
  a === undefined ? b === undefined : b !== undefined && a.code === b.code && a.line === b.line && a.column === b.column
const show = (e: WasmError | undefined) => (e === undefined ? "ok" : `${e.code} ${e.line}:${e.column}`)

/** Broken copies of a document: cut, a closer, a comma, a quote put in, at a few places. */
const broken = (text: string): string[] => {
  const at = (f: number) => Math.floor(f * text.length)
  return [
    text.slice(0, at(0.5)),
    text.slice(0, at(0.3)) + "}" + text.slice(at(0.3)),
    text.slice(0, at(0.7)) + "," + text.slice(at(0.7)),
    text.slice(0, at(0.2)) + '"' + text.slice(at(0.2)),
    text.slice(0, at(0.9)) + "\n" + text.slice(at(0.9)),
  ]
}

const corpus = async (w: HausWasm, source: string): Promise<void> => {
  const c = readCorpus(source)
  const schemas = compileSchemaFile(c.schemaText).schemas
  let checked = 0
  let errorsChecked = 0
  const codes = new Map<string, number>()
  const nonAscii = c.docs.filter((d) => !/^[\x00-\x7f]*$/.test(d.haus)).length
  for (const d of c.docs) {
    const v = parse(d.haus)
    let len = w.write(d.haus)
    // (a) the Value tree, from a string and from bytes
    if (!same(v, w.parse(len))) differ(`${source} ${d.id}: parse`)
    if (JSON.stringify(w.parseLoose(len)) !== JSON.stringify(looseOf(v))) differ(`${source} ${d.id}: parseLoose`)
    // (b) check, canonical form, hash, self-describing JSON
    if (w.check(len) !== undefined) differ(`${source} ${d.id}: check (tape) rejects it: ${show(w.check(len))}`)
    if (w.checkRef(len) !== undefined) differ(`${source} ${d.id}: check (rust/haus) rejects it`)
    if (w.canonical(len) !== canonical(v)) differ(`${source} ${d.id}: canonical`)
    if (w.hash(len) !== (await hash(v))) differ(`${source} ${d.id}: hash`)
    if (w.toHausJson(len) !== toHausJson(v)) differ(`${source} ${d.id}: toHausJson`)
    // (c) a few fields through the tape
    const paths = hausPaths(v)
    if (w.parseTape(len, false, false) !== 1) differ(`${source} ${d.id}: parseTape`)
    const found = w.lookup(encodePaths(paths), paths.length)
    paths.forEach((p, k) => {
      const want = hausGet(v, p)
      const got = found[k]
      if (want === undefined || got === undefined || !same(want, got)) differ(`${source} ${d.id}: lookup ${JSON.stringify(p)}`)
    })
    const j = JSON.parse(d.json) as unknown
    if (jsonPaths(j).some((p) => jsonGet(j, p) === undefined)) differ(`${source} ${d.id}: JSON paths`)
    // (d) the numbers of geometry
    if (source === "geojson") {
      const want = hausGeometry(v)
      if (!sameFloats(w.geometryFloats(len), want)) differ(`${source} ${d.id}: geometry floats (WebAssembly)`)
      if (!sameFloats(jsGeometry(j), want)) differ(`${source} ${d.id}: geometry floats (JSON.parse)`)
      if (!sameFloats(jsGeometry(h.parse(schemas[d.root]!, d.haus)), want)) differ(`${source} ${d.id}: geometry floats (h.parse)`)
    }
    // the same from bytes
    len = w.writeBytes(d.hausBytes)
    if (!same(v, w.parse(len, d.haus, true))) differ(`${source} ${d.id}: parse (bytes)`)
    if (w.canonical(len, true) !== canonical(v)) differ(`${source} ${d.id}: canonical (bytes)`)
    // broken copies: the same error code, line and column
    for (const b of broken(d.haus)) {
      const want = tsError(() => parse(b))
      const l = w.write(b)
      const got = w.check(l)
      if (!sameError(want, got)) differ(`${source} ${d.id}: error ${show(want)} (TypeScript), ${show(got)} (tape)`)
      const ref = w.checkRef(l)
      if (want?.code !== ref?.code) differ(`${source} ${d.id}: error ${show(want)} (TypeScript), ${show(ref)} (rust/haus)`)
      codes.set(want?.code ?? "ok", (codes.get(want?.code ?? "ok") ?? 0) + 1)
      errorsChecked++
    }
    checked++
  }
  if (source === "geojson") {
    // (d) the whole corpus as one stream, into one column
    const values = parseAll(c.allHaus)
    const want = hausGeometryAll(values)
    if (!sameFloats(w.geometryFloats(w.write(c.allHaus), false, true), want)) differ(`${source}: stream geometry floats (WebAssembly)`)
    if (!sameFloats(jsGeometryAll(JSON.parse(c.allJson) as unknown[]), want)) differ(`${source}: stream geometry floats (JSON.parse)`)
    if (!sameFloats(jsGeometryAll(values.map((v, k) => h.decode(schemas[c.docs[k]!.root]!, v))), want)) differ(`${source}: stream geometry floats (h.decode)`)
  }
  const byCode = [...codes].sort((a, b) => b[1] - a[1]).map(([k, n]) => `${k} ${n}`).join(", ")
  console.log(`  ${source}: ${checked} documents (${nonAscii} not ASCII) (parse, parseLoose, check, canonical, hash, toHausJson, lookup${source === "geojson" ? ", geometry floats, and of the corpus as one stream" : ""}; from a string and from bytes), ${errorsChecked} broken copies (${byCode})`)
}

const suite = async (w: HausWasm): Promise<void> => {
  const fatal = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })
  let valid = 0
  let invalid = 0
  for (const f of readdirSync(join(SUITE, "valid")).filter((f) => f.endsWith(".haus")).sort()) {
    const text = readFileSync(join(SUITE, "valid", f), "utf8")
    const want = parseAll(text)
    const len = w.write(text)
    const got = w.parseAll(len)
    if (want.length !== got.length || !want.every((v, i) => same(v, got[i]!))) differ(`valid/${f}: parseAll`)
    if (want.length === 1) {
      if (w.canonical(len) !== canonical(want[0]!)) differ(`valid/${f}: canonical`)
      if (w.hash(len) !== (await hash(want[0]!))) differ(`valid/${f}: hash`)
      if (w.toHausJson(len) !== toHausJson(want[0]!)) differ(`valid/${f}: toHausJson`)
    }
    valid++
  }
  for (const f of readdirSync(join(SUITE, "invalid")).filter((f) => f.endsWith(".haus")).sort()) {
    const bytes = new Uint8Array(readFileSync(join(SUITE, "invalid", f)))
    const expected = readFileSync(join(SUITE, "invalid", f.replace(/\.haus$/, ".error")), "utf8").trim()
    let ts: WasmError | undefined
    try {
      const text = fatal.decode(bytes)
      ts = tsError(() => parseAll(text))
    } catch (e) {
      if (e instanceof HausSyntaxError || !(e instanceof TypeError)) throw e
      ts = { code: "invalid-utf8", line: 0, column: 0 }
    }
    const len = w.writeBytes(bytes)
    const tape = w.check(len, true, false)
    const ref = w.checkRef(len, true)
    if (tape?.code !== expected) differ(`invalid/${f}: expected ${expected}, tape ${show(tape)}`)
    if (ref?.code !== expected) differ(`invalid/${f}: expected ${expected}, rust/haus ${show(ref)}`)
    if (ts?.code !== expected) differ(`invalid/${f}: expected ${expected}, TypeScript ${show(ts)}`)
    else if (ts.code !== "invalid-utf8" && !sameError(ts, tape)) differ(`invalid/${f}: TypeScript ${show(ts)}, tape ${show(tape)}`)
    invalid++
  }
  console.log(`  test-suite: ${valid} valid files (parseAll; canonical, hash, toHausJson where one value), ${invalid} invalid (code; line and column against TypeScript)`)
}

for (const variant of VARIANTS) {
  const w = loadVariant(variant)
  console.log(`${variant}.wasm`)
  for (const source of SOURCES) await corpus(w, source)
  await suite(w)
}
console.log(differences === 0 ? "no differences" : `${differences} differences`)
process.exitCode = differences === 0 ? 0 : 1
