/**
 * Schema files that import each other, and packages, on a real disk (spec §13.3, packages.md): does the entry file's
 * schema load, or with which code is it refused? The random trees are the old fuzzer's: its generator, unchanged. Before
 * them come complete lists of small trees (./import-lists.ts).
 *
 * Lean resolves a model of the same tree (spec/lean/Haus/Packages), which this file writes for it; so what isn't checked
 * is that the disk is what the model says. Lean doesn't print the types that a file defines and imports: they are read
 * from its text here, and what rests on this is counted apart.
 */
import { Array, Formatter, Iterable, Option, Order, pipe, Record, String } from "effect"
import { Hex } from "effect/encoding"
import { type Entry as OldEntry, importCase, smallerImports } from "../../../src/imports-gen.ts"
import { Rng } from "../../../src/generate.ts"
import { type Result, Said } from "../core/answer.ts"
import { compared, Comparison } from "../core/judge.ts"
import type { Coverage, Mode } from "../run/fuzz.ts"
import type { TreeEntry } from "../run/input.ts"
import { errorOf } from "../values/places.ts"
import { KNOWN_IMPORTS } from "./known.ts"

export type Entry =
  | { readonly kind: "File"; readonly path: string; readonly text: string }
  | { readonly kind: "Link"; readonly path: string; readonly target: string }
  /** `package.haus` and `schema.haus` in a folder. */
  | { readonly kind: "Package"; readonly dir: string; readonly name: string; readonly version: string; readonly schema: string }
  /** A file of so many spaces. */
  | { readonly kind: "Large"; readonly path: string; readonly spaces: number }

export interface ImportCase {
  readonly kind: string
  readonly files: ReadonlyArray<Entry>
  readonly entry: string
  /** The build's `root` option. */
  readonly rootDir?: string | undefined
  /** Folders of packages, and folders whose subfolders are packages, given to the build. */
  readonly packages?: ReadonlyArray<string>
  readonly folders?: ReadonlyArray<string>
  /** It may have several mistakes: which one is reported is open (spec §17). */
  readonly several: boolean
  /** The codes that it was made to get, or `ok`. */
  readonly want?: ReadonlyArray<string>
}

const RANDOM = "random trees"

// ── the tree, on disk and for Lean ───────────────────────────

const treeOf = ({ files, rootDir }: ImportCase): ReadonlyArray<TreeEntry> => {
  const isLink = (e: Entry): boolean => e.kind === "Link"
  const [links, others] = [Array.filter(files, isLink), Array.filter(files, (e) => !isLink(e))]
  return [
    ...Array.flatMap([...others, ...links], (e): ReadonlyArray<TreeEntry> => {
      switch (e.kind) {
        case "File":
          return [{ path: e.path, text: e.text }]
        case "Link":
          return [{ path: e.path, link: e.target }]
        case "Large":
          return [{ path: e.path, spaces: e.spaces }]
        case "Package":
          return [
            { path: `${e.dir}/package.haus`, text: `{ name: ${Formatter.formatJson(e.name)}, version: ${Formatter.formatJson(e.version)} }` },
            { path: `${e.dir}/schema.haus`, text: e.schema },
          ]
      }
    }),
    // The root option may name a folder that nothing else makes.
    ...(rootDir === undefined || hasFolder(files, rootDir) ? [] : [{ path: rootDir, folder: true } as const]),
  ]
}

/** Whether a file is in the folder, or a link is at its path. */
const hasFolder = (files: ReadonlyArray<Entry>, folder: string): boolean =>
  Array.some(files, (e) => (e.kind === "Link" ? e.path === folder : String.startsWith(`${folder}/`)(e.kind === "Package" ? `${e.dir}/` : e.path) || (e.kind !== "Package" && e.path === folder)))

const text = (s: string): string => Formatter.formatJson(s)
const list = (items: ReadonlyArray<string>): string => `[${Array.join(items, ", ")}]`

/** The case in the format of the package suite (test-suite/README.md), in one line. */
export const leanLine = ({ files, entry, rootDir, packages = [], folders = [] }: ImportCase): string => {
  const entries = Array.map(files, (e) => {
    switch (e.kind) {
      case "File":
        return `File(${text(e.path)}, ${text(e.text)})`
      case "Link":
        return `Link(${text(e.path)}, ${text(e.target)})`
      case "Large":
        return `Large(${text(e.path)}, ${e.spaces})`
      case "Package":
        return `Package(${text(e.dir)}, ${text(e.name)}, ${text(e.version)}, ${text(e.schema)})`
    }
  })
  const root = rootDir === undefined ? [] : [`rootDir: ${text(rootDir)}`]
  // Lean's tree has only what its entries make.
  const folder = rootDir === undefined || hasFolder(files, rootDir) ? [] : [`File(${text(`${rootDir}/.keep`)}, "")`]
  const mode = `Explicit { packages: ${list(Array.map(packages, text))}, folders: ${list(Array.map(folders, text))} }`
  return `Case { ${Array.join(['name: "c"', ...root, `files: ${list([...entries, ...folder])}`, `root: ${text(entry)}`, `mode: ${mode}`, "expect: Ok { packages: [] }"], ", ")} },`
}

const hex = (s: string): string => Hex.encode(new TextEncoder().encode(s))
export const hasPackages = ({ packages = [], folders = [] }: ImportCase): boolean => packages.length > 0 || folders.length > 0

/** `ENTRY ROOT` for the bindings' own programs, and `packages ENTRY ROOT PACKAGES FOLDERS` for ours (./typescript.ts, ./host.py). */
export const importLine = (c: ImportCase, folder: string): string => {
  const at = (path: string): string => hex(`${folder}/${path}`)
  const all = (paths: ReadonlyArray<string>): string => (paths.length === 0 ? "-" : Array.join(Array.map(paths, at), ","))
  const line = `${at(c.entry)} ${c.rootDir === undefined ? "-" : at(c.rootDir)}`
  return hasPackages(c) ? `packages ${line} ${all(c.packages ?? [])} ${all(c.folders ?? [])}` : line
}

export const importTrees = treeOf

// ── the entry file's types ───────────────────────────────────

/** Where a path leads, its links followed; none after too many of them. */
const real = (links: Record.ReadonlyRecord<string, string>, path: string, left = 10): Option.Option<string> => {
  if (left === 0) return Option.none()
  const steps = Array.filter(String.split(path, "/"), (s) => s !== "." && s !== "")
  const up = Array.findFirstIndex(steps, (s, i) => s === ".." && i > 0)
  if (Option.isSome(up)) return real(links, Array.join([...Array.take(steps, up.value - 1), ...Array.drop(steps, up.value + 1)], "/"), left)
  const prefixes = Array.map(steps, (_, i) => ({ at: Array.join(Array.take(steps, i + 1), "/"), folder: Array.take(steps, i), rest: Array.drop(steps, i + 1) }))
  return Option.match(Array.findFirst(prefixes, ({ at }) => Record.has(links, at)), {
    onNone: () => Option.some(Array.join(steps, "/")),
    onSome: ({ at, folder, rest }) => real(links, Array.join([...folder, links[at] ?? "", ...rest], "/"), left - 1),
  })
}

const sorted = (names: ReadonlyArray<string>): string => (names.length === 0 ? "-" : Array.join(Array.sort(names, Order.String), ","))

/** The names that the entry file defines, and those that it imports, as its text says. */
export const typesOf = ({ files, entry }: ImportCase): Option.Option<Result> => {
  const links = Record.fromEntries(Array.flatMap(files, (e) => (e.kind === "Link" ? [[e.path, e.target] as const] : [])))
  const texts = Record.fromEntries(Array.flatMap(files, (e) => (e.kind === "File" ? [[e.path, e.text] as const] : e.kind === "Large" ? [[e.path, ""] as const] : e.kind === "Package" ? [[`${e.dir}/schema.haus`, e.schema] as const] : [])))
  return Option.map(Option.flatMap(real(links, entry), (path) => Record.get(texts, path)), (source) => ({
    "own types": sorted(Array.map(Array.fromIterable(String.matchAll(/^type ([A-Z]\w*)/gm)(source)), ([, name = ""]) => name)),
    "imported types": sorted(Array.flatMap(Array.fromIterable(String.matchAll(/^import \S+ \(([^)]*)\)/gm)(source)), ([, names = ""]) => Array.map(String.split(names, ","), String.trim))),
  }))
}

// ── comparing ────────────────────────────────────────────────

export const NAMES = "the names of the entry file's types, which Lean doesn't print: they are those in its text"
const SEVERAL = "another code than lean's for a tree that may have several mistakes: nobody says whether it has that one"
const PACKAGES = "packages"

const compareTypes = (c: ImportCase, judge: Result, { [PACKAGES]: packages, ...types }: Result): Comparison => {
  if (packages !== undefined && packages !== judge[PACKAGES]) return Comparison.Wrong({ kind: "another list of packages" })
  const right = typesOf(c)
  const isSame = Option.exists(right, (known) => Comparison.$is("Right")(compared(Said.Accepted({ result: known }), Said.Accepted({ result: types }))) && Record.size(types) === Record.size(known))
  return isSame ? Comparison.Beyond({ why: NAMES }) : Comparison.Wrong({ kind: "another set of types" })
}

const compare = (c: ImportCase, judge: Said, got: Said): Comparison => {
  if (judge._tag === "Accepted" && got._tag === "Accepted") return compareTypes(c, judge.result, got.result)
  const comparison = compared(judge, got)
  const isAnother = Comparison.$is("Wrong")(comparison) && c.several && Option.isSome(errorOf(judge)) && Option.isSome(errorOf(got))
  return isAnother ? Comparison.Beyond({ why: SEVERAL }) : comparison
}

/** What Lean's answer is called in a case's `want`. */
const codeOf = (judge: Said): string => Option.match(errorOf(judge), { onNone: () => "ok", onSome: (e) => e.code })

// ── the mode ─────────────────────────────────────────────────

const withNames = (e: OldEntry): Entry => (e.kind === "Package" ? { ...e, name: "@acme/p", version: "1.0.0" } : e)
const withoutNames = (e: Entry): ReadonlyArray<OldEntry> => (e.kind === "Large" ? [] : e.kind === "Package" ? [{ kind: e.kind, dir: e.dir, schema: e.schema }] : [e])

export const isListed = (c: ImportCase): boolean => c.kind !== RANDOM

/** Without one of its files, or a line of one, or the root option. Such a tree may have more mistakes. */
const smaller = (c: ImportCase): ReadonlyArray<ImportCase> => {
  const old = Array.flatMap(c.files, withoutNames)
  if (hasPackages(c) || old.length !== c.files.length || old.length > 40) return []
  return Array.map(smallerImports({ files: old, entry: c.entry, suspects: 0, ...(c.rootDir === undefined ? {} : { rootDir: c.rootDir }) }), ({ files, entry, rootDir }) => ({ kind: c.kind, files: Array.map(files, withNames), entry, rootDir, several: c.several }))
}

const LONGEST = 1500
const show = (c: ImportCase): string => {
  const line = leanLine(c)
  return `${c.kind}: ${line.length > LONGEST ? `${String.takeLeft(line, LONGEST)}… (${c.files.length} files)` : line}`
}

export const importMode = (listed: ReadonlyArray<ImportCase>, coverage: Option.Option<Coverage<ImportCase>>): Mode<ImportCase> => ({
  name: "import",
  listed,
  random: (seed) => {
    const rng = new Rng(seed)
    return Iterable.makeBy((): ImportCase => pipe(importCase(rng), ({ files, entry, rootDir, suspects }) => ({ kind: RANDOM, files: Array.map(files, withNames), entry, rootDir, several: suspects > 1 })))
  },
  show,
  kind: (c) => c.kind,
  again: Array.of,
  smaller,
  laws: (c, judge) => (c.want === undefined || Array.contains(c.want, codeOf(judge)) ? [] : [`what spec §13.3 says of the tree: ${Array.join(c.want, " or ")}`]),
  follow: () => [],
  apart: (c) => (hasPackages(c) ? "packages" : "files"),
  compare: (c, judge, _, got) => compare(c, judge, got),
  known: KNOWN_IMPORTS,
  ...Option.match(coverage, { onNone: () => ({}), onSome: (table) => ({ coverage: table }) }),
})
