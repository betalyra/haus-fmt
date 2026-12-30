/**
 * The schema decoders of the TypeScript packages: for each case, decode the
 * value with the named type of the suite's schema file, encode the result, and
 * write its canonical form (spec §12). ../values/typescript.ts runs
 * them as a program of its own.
 */
import { readdirSync, readFileSync, writeFileSync } from "node:fs"
import { createRequire } from "node:module"
import { join } from "node:path"
import { pathToFileURL } from "node:url"
import { canonical, compileSchemaFile, HausSyntaxError, parseAll } from "../../../typescript/packages/haus/dist/index.js"
import * as h from "../../../typescript/packages/haus/dist/schema.js"
import { checkCase } from "./codec.ts"
import type { SchemaCase } from "../plain/schema-cases.ts"

/**
 * `ok` with the canonical form of the encoded result, `err` (any reason), or
 * a crash. An `err` has its code (spec §17) and its place (`$.items[2].price`, arguments as `[i]`).
 */
export type Outcome =
  | { readonly kind: "ok"; readonly text: string }
  | { readonly kind: "err"; readonly reason: string; readonly code?: string; readonly place?: string }
  | { readonly kind: "crash"; readonly reason: string }

export interface SchemaRunner {
  readonly name: string
  run(file: string, cases: readonly SchemaCase[]): Outcome[]
}

const root = new URL("../../..", import.meta.url).pathname

/** The single value of a case's text, or why it isn't one. */
function single(text: string): { value: any } | { error: string } {
  try {
    const vs = parseAll(text)
    return vs.length === 1 ? { value: vs[0] } : { error: "not a single value" }
  } catch (e) {
    return { error: `not a single value: ${(e as Error).message}` }
  }
}

/** A runner in this process: decode and encode for one case, or throw. */
function inProcess(name: string, roundtrip: (suite: string, type: string, value: any) => Outcome): SchemaRunner {
  return {
    name,
    run: (_file, cases) =>
      cases.map((c) => {
        const v = single(c.text)
        if ("error" in v) return { kind: "err", reason: v.error }
        try {
          return roundtrip(c.suite, c.type, v.value)
        } catch (e) {
          return { kind: "crash", reason: `CRASH: ${e instanceof Error ? `${e.name}: ${e.message}` : String(e)}`.slice(0, 300) }
        }
      }),
  }
}

/** @haus-fmt/haus: `compileSchemaFile`, `h.decode`, `h.encode`. */
export function typescriptRunner(texts: ReadonlyMap<string, string>): SchemaRunner {
  const compiled = new Map([...texts].map(([s, t]) => [s, compileSchemaFile(t).schemas as Record<string, h.Schema<unknown>>]))
  return inProcess("typescript", (suite, type, value) => {
    const schema = compiled.get(suite)?.[type]
    if (!schema) return { kind: "crash", reason: `CRASH: no type ${suite}.${type}` }
    let decoded: unknown
    try {
      decoded = h.decode(schema, value)
    } catch (e) {
      if (e instanceof h.HausDecodeError || e instanceof h.HausRuleRejectedError) return { kind: "err", reason: e.message, code: e.code, place: h.formatPath(e.path) }
      throw e
    }
    try {
      // Secrets written in full, as every runner writes them (spec §15: only with revealSecrets).
      return { kind: "ok", text: canonical(h.encode(schema, decoded, { revealSecrets: true })) }
    } catch (e) {
      // Encoding what was decoded must work (spec §15): an encode error is a finding.
      if (e instanceof h.HausEncodeError) return { kind: "crash", reason: `CRASH: encoding failed: ${e.message}` }
      throw e
    }
  })
}

/**
 * @haus-fmt/haus's compiled codecs: `h.parse` of the case's text and
 * `h.stringify` (minimised) of the result, on the generic path, checked
 * against the closures (codec.ts), generated code made at runtime, and code
 * generated ahead of time by @haus-fmt/import (each suite file built into a
 * module with `optimize` for all its types and loaded, codegen.ts `prebuilt`,
 * which marks them as `h.optimize` does), in this process (codec.ts here), on
 * the case and on texts and values near it: a difference is a crash. The
 * generic path's outcome is compared with Lean's, as for the other runners.
 */
export async function codecRunner(texts: ReadonlyMap<string, string>, dirs: readonly string[], out: string): Promise<SchemaRunner> {
  const compiled = new Map([...texts].map(([s, t]) => [s, compileSchemaFile(t).schemas as Record<string, h.Schema<unknown>>]))
  // Each schema file as @haus-fmt/import builds it for the plain target, codecs generated ahead for every type.
  const dist = join(root, "typescript/packages/import/dist")
  const { backend, moduleFor, optimizeOf, packagesOf } = await import(pathToFileURL(join(dist, "generate.js")).href)
  const built = new Map<string, Record<string, h.Schema<unknown>>>()
  for (const dir of dirs) {
    for (const f of readdirSync(dir).filter((name) => name.endsWith(".schema.haus"))) {
      const path = join(dir, f)
      const text = readFileSync(path, "utf8")
      // No packages but the official ones, which are built in (packages.md §2: none is looked for).
      const plain = await backend("plain", packagesOf({}, dir), optimizeOf({ optimize: { [f]: Object.keys(compileSchemaFile(text).schemas) } }, dir))
      const { code } = moduleFor(text, path, plain, (p: string) => pathToFileURL(join(dist, `${p}.js`)).href)
      if (!code.includes("prebuilt(schema, ")) throw new Error(`${f}: @haus-fmt/import generated no codecs`)
      const file = join(out, `built-${f}.mjs`)
      writeFileSync(file, code)
      // Every type is listed, so the module marks each as h.optimize does. The module
      // exports the compiled schema and a handle for each type; the engine's schemas
      // of the file's own types are the ones the generated code was registered for.
      const mod = (await import(pathToFileURL(file).href)) as { schema: { engine(): { schemas: Record<string, h.Schema<unknown>> } } }
      built.set(f.replace(".schema.haus", ""), mod.schema.engine().schemas)
    }
  }
  return {
    name: "typescript-codec",
    run: (_file, cases) =>
      cases.map((c): Outcome => {
        const schema = compiled.get(c.suite)?.[c.type]
        const ahead = built.get(c.suite)?.[c.type]
        if (!schema || !ahead) return { kind: "crash", reason: `CRASH: no type ${c.suite}.${c.type}` }
        try {
          const r = checkCase({ schema, built: ahead }, c.text)
          if (r.problem !== undefined) return { kind: "crash", reason: `CRASH: the compiled and generic paths differ: ${r.problem}`.slice(0, 400) }
          if (!r.decoded.ok) {
            const e = r.decoded.error
            // Not one value (as the other in-process runners say it): no code.
            if (e instanceof HausSyntaxError || (e instanceof h.HausDecodeError && e.code === "not-one-value")) return { kind: "err", reason: e.message }
            if (e instanceof h.HausDecodeError || e instanceof h.HausRuleRejectedError) return { kind: "err", reason: e.message, code: e.code, place: h.formatPath(e.path) }
            throw e
          }
          const encoded = r.encoded!
          // Encoding what was decoded must work (spec §15): an encode error is a finding.
          if (!encoded.ok) return { kind: "crash", reason: `CRASH: encoding failed: ${String(encoded.error)}` }
          return { kind: "ok", text: canonical(parseAll(encoded.value as string)[0]!) }
        } catch (e) {
          return { kind: "crash", reason: `CRASH: ${e instanceof Error ? `${e.name}: ${e.message}` : String(e)}`.slice(0, 300) }
        }
      }),
  }
}

/** @haus-fmt/effect: its schema builder (`compileSchemaFile`, the module behind `Haus.compile`), `decodeValue`, `encodeValue`. */
export async function effectRunner(texts: ReadonlyMap<string, string>): Promise<SchemaRunner> {
  const dir = join(root, "typescript/packages/effect")
  const Haus = await import(pathToFileURL(join(dir, "dist/index.js")).href)
  const { compileSchemaFile } = await import(pathToFileURL(join(dir, "dist/schema-file.js")).href)
  const effectEntry = createRequire(join(dir, "package.json")).resolve("effect")
  const { Effect, Exit, Cause, Option } = await import(pathToFileURL(effectEntry).href)
  const compiled = new Map([...texts].map(([s, t]) => [s, compileSchemaFile(t).schemas]))
  return inProcess("effect", (suite, type, value) => {
    const schema = compiled.get(suite)?.[type]
    if (!schema) return { kind: "crash", reason: `CRASH: no type ${suite}.${type}` }
    const decoded = Effect.runSyncExit(Haus.decodeValue(schema)(value))
    if (Exit.isFailure(decoded)) {
      if (Cause.hasDies(decoded.cause)) return { kind: "crash", reason: `CRASH: ${String(decoded.cause).slice(0, 300)}` }
      // A HausSchemaError, with its code (spec §17) and its place in the haus value.
      const e = Option.getOrUndefined(Cause.findErrorOption(decoded.cause))
      return { kind: "err", reason: String(decoded.cause).slice(0, 300), ...(e?.code ? { code: e.code, place: e.place ?? "$" } : {}) }
    }
    const encoded = Effect.runSyncExit(Haus.encodeValue(schema)(decoded.value, { revealSecrets: true }))
    if (Exit.isFailure(encoded)) return { kind: "crash", reason: `CRASH: encoding failed: ${String(encoded.cause).slice(0, 300)}` }
    return { kind: "ok", text: canonical(encoded.value) }
  })
}
