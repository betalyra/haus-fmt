/**
 * Checks test-suite/bugs.haus, the list of bugs that were found: every place
 * it names exists, and every bug has something that finds it in all bindings,
 * or says why not and has a test in each binding that had it.
 *
 *   node spec/scripts/bugs.ts
 *
 * Needs the TypeScript binding, built to dist/ by `pnpm build` (HAUS_TS_DIST for another build).
 */
import { existsSync, readFileSync } from "node:fs"
import { join, resolve } from "node:path"

const root = resolve(import.meta.dirname, "../..")
const dist = process.env.HAUS_TS_DIST ?? join(root, "typescript/packages/haus/dist")
const { compileSchemaFile, parseAll } = (await import(join(dist, "index.js"))) as typeof import("../../typescript/packages/haus/src/index.ts")
const h = (await import(join(dist, "schema.js"))) as typeof import("../../typescript/packages/haus/src/schema.ts")

interface Bug {
  readonly bug: string
  readonly in: readonly { readonly _tag: string }[]
  readonly everywhere?: readonly string[]
  readonly own?: readonly string[]
  readonly why?: string
}

/** The folder of each binding's tests; the others have none of their own to ask for. */
const FOLDERS: Readonly<Record<string, string>> = {
  TypeScript: "typescript/packages/", Effect: "typescript/packages/effect/", Rust: "rust/", Python: "python/", Go: "go/", Zig: "zig/",
  Swift: "swift/", Jvm: "jvm/", Ocaml: "ocaml/", Roc: "roc/", Blood: "blood/", Lean: "spec/lean/",
}

const read = (file: string) => readFileSync(join(root, file), "utf8")
const type = compileSchemaFile(read("test-suite/bugs.schema.haus")).schemas.Bug as import("../../typescript/packages/haus/src/schema.ts").Schema<Bug>
const bugs = parseAll(read("test-suite/bugs.haus")).map((v) => h.decode(type, v))

const missing = (place: string): string | undefined => {
  const at = place.indexOf("#")
  const [file, text] = [place.slice(0, at), place.slice(at + 1)]
  if (at < 0 || text === "") return `"${place}" isn't FILE#TEXT`
  if (!existsSync(join(root, file))) return `there is no file ${file}`
  return read(file).includes(text) ? undefined : `${file} has no "${text}"`
}

const problems = bugs.flatMap((b) => {
  const [everywhere, own] = [b.everywhere ?? [], b.own ?? []]
  const untested = b.in.map((x) => x._tag).filter((x) => x in FOLDERS && !own.some((p) => p.startsWith(FOLDERS[x]!)))
  return [
    ...[...everywhere, ...own].flatMap((p) => missing(p) ?? []),
    ...everywhere.filter((p) => !/^(test-suite|fuzz)\//.test(p)).map((p) => `${p} isn't run by every binding: only test-suite/ and fuzz/ are`),
    ...(everywhere.length > 0 ? [] : b.why === undefined ? ["nothing finds it in every binding, and it doesn't say why"] : untested.map((x) => `no test of its own in ${x}, which had it`)),
  ].map((p) => `${b.bug.slice(0, 70)}…: ${p}`)
})
for (const p of problems) console.error(p)
const shared = bugs.filter((b) => (b.everywhere ?? []).length > 0).length
console.log(`${bugs.length} bugs: ${shared} found in every binding, ${bugs.length - shared} by tests of single ones; ${problems.length} problems`)
process.exitCode = problems.length > 0 ? 1 : 0
