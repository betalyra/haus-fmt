/**
 * The trees of files of the import fuzzer (imports.ts, which says what they are). A file of its own because the new
 * fuzzer (../next/src/api/imports.ts) runs the same trees.
 */
import type { Rng } from "./generate.ts"

/** The directory of a relative path, as node:path's. */
const dirname = (path: string): string => (path.includes("/") ? path.slice(0, path.lastIndexOf("/")) : ".")

export type Entry =
  | { readonly kind: "File"; readonly path: string; readonly text: string }
  | { readonly kind: "Link"; readonly path: string; readonly target: string }
  | { readonly kind: "Package"; readonly dir: string; readonly schema: string }

export interface ImportCase {
  readonly files: readonly Entry[]
  /** The entry file, relative to the case's directory. */
  readonly entry: string
  /** The build's `root` option, relative to the case's directory. */
  readonly rootDir?: string
  /** Imports that may fail (spelled wrong, through a link, into a package…): codes are compared where there is at most one. */
  readonly suspects: number
}

// ── generating ───────────────────────────────────────────────

// Paths are ASCII (grammar.ebnf, `path_name`): a name in another script can't be imported (misspell writes such paths).
const NAMES = ["common", "x", "y", "util", "money", "Common", "X", "a-b", "_z", "9", "v1.2"]
const NOT_ASCII = ["café", "café", "a-b", "_z", "9"]
const DIRS = ["sub", "lib", "shared", "Lib", "inner", "deep/er", "x.schema.haus"]

/** `to` (a file without `.schema.haus`) as a relative import from the directory `from`. */
function relative(from: string, to: string): string {
  const f = from === "" ? [] : from.split("/")
  const t = to.split("/")
  let i = 0
  while (i < f.length && i < t.length - 1 && f[i] === t[i]) i++
  const up = f.length - i
  return (up === 0 ? "./" : "../".repeat(up)) + t.slice(i).join("/")
}

/** A path spelled wrong in one of the ways §13.3 rules out, or that names another file. */
function misspell(r: Rng, path: string): string {
  const names = path.split("/")
  const named = names.map((n, i) => (n !== "." && n !== ".." ? i : -1)).filter((i) => i >= 0)
  const at = r.pick(named)
  const swap = (f: (n: string) => string) => names.map((n, i) => (i === at ? f(n) : n)).join("/")
  switch (r.int(12)) {
    case 0: return swap((n) => (n[0] === n[0]!.toUpperCase() ? n.toLowerCase() : n[0]!.toUpperCase() + n.slice(1)))
    case 1: return swap(() => r.pick(NOT_ASCII))
    case 2: return path + "/"
    case 3: return path.replace("/", "//")
    case 4: return names.slice(0, -1).join("/") + "/./" + names[names.length - 1]
    case 5: return names.slice(0, -1).join("/") + "/../" + names.slice(-1)[0]
    case 6: return "./" + path
    case 7: return path.replace(/^\.\//, "")
    case 8: return path + ".schema.haus"
    case 9: return "../" + path.replace(/^\.\//, "")
    case 10: return r.pick(["./", "../", "./.", "..", ".", "../..", "./..", "./ x"])
    default: return "../".repeat(1 + r.int(4)) + names.filter((n) => n !== "." && n !== "..").join("/")
  }
}

export function importCase(r: Rng): ImportCase {
  const files: Entry[] = []
  /** Names already in each directory, as a file system that ignores case and normalization sees them. */
  const taken = new Map<string, Set<string>>()
  /** What each path is: a directory or a file (a link counts as a file). */
  const claimed = new Map<string, "dir" | "file">()
  /** Claims `path` for a file, and its parents for directories; false if that clashes with what is there. */
  const claim = (path: string): boolean => {
    const parts = path.split("/")
    const wants = parts.map((_, i) => [parts.slice(0, i + 1).join("/"), i === parts.length - 1 ? "file" : "dir"] as const)
    for (const [full, kind] of wants) {
      const dir = dirname(full) === "." ? "" : dirname(full)
      const key = full.split("/").pop()!.normalize("NFC").toLowerCase()
      const had = claimed.get(full)
      // A name already there must be this very name, and a directory on the way; nothing spelled otherwise.
      if (had !== undefined ? had !== kind || kind === "file" : taken.get(dir)?.has(key)) return false
    }
    for (const [full, kind] of wants) {
      const dir = dirname(full) === "." ? "" : dirname(full)
      taken.set(dir, (taken.get(dir) ?? new Set()).add(full.split("/").pop()!.normalize("NFC").toLowerCase()))
      claimed.set(full, kind)
    }
    return true
  }

  const base = r.pick(["", "proj/", "w/proj/"])
  const entryDir = base + r.pick(["app", "app/sub", "a/b/c", "src", "app/Lib"])
  const parent = dirname(entryDir) === "." ? "" : dirname(entryDir)
  const at = (d: string, n: string) => (d === "" ? n : `${d}/${n}`)
  const spots = [entryDir, at(entryDir, r.pick(DIRS)), parent, at(parent, r.pick(DIRS)), at(base.replace(/\/$/, ""), "shared"), "outside", at(entryDir, "deep/er/still")]

  // The entry file first: the other files' directories must not clash with its own.
  const entryName = r.pick(["a", "main", "é", "Root"])
  const entry = `${entryDir}/${entryName}.schema.haus`
  claim(entry)
  // The schema files other than the entry file (without .schema.haus), each defining T1, T2, …
  const targets: string[] = []
  const k = 1 + r.int(4)
  for (let i = 0; i < k * 2 && targets.length < k; i++) {
    const t = at(r.pick(spots), r.pick(NAMES))
    if (targets.includes(t) || !claim(t + ".schema.haus")) continue
    targets.push(t)
  }
  let suspects = 0
  const texts = new Map<string, string[]>()
  const link = (path: string, target: string): boolean => {
    if (!claim(path)) return false
    files.push({ kind: "Link", path, target })
    return true
  }
  /** An import of target j from the directory `from`, spelled right or not. */
  const importOf = (from: string, j: number): string => {
    let p = relative(from, targets[j]!)
    if (r.chance(0.12)) (p = misspell(r, p)), suspects++
    else reached.push(targets[j]!)
    return `import ${p} (T${j + 1})`
  }
  /** The files imports spelled right reach: one outside the root is a mistake too (counted below). */
  const reached: string[] = []
  targets.forEach((t, j) => {
    const lines: string[] = []
    const deps = targets.map((_, m) => m).filter((m) => m > j && r.chance(0.3))
    // Now and then a cycle: back to an earlier file. That is a mistake, as a wrong import is.
    if (j > 0 && r.chance(0.03)) deps.push(0), suspects++
    for (const m of deps) lines.push(importOf(dirname(t) === "." ? "" : dirname(t), m))
    lines.push(deps.length ? `type T${j + 1} = { ${deps.map((m) => `f${m + 1}: T${m + 1}`).join(", ")} }` : `type T${j + 1} = Int`)
    texts.set(t, lines)
  })
  const uses = targets.map((_, j) => j).filter(() => r.chance(0.6))
  if (uses.length === 0 && targets.length) uses.push(0)
  const entryLines = uses.map((j) => importOf(entryDir, j))

  // Links: a directory or a file on an import's path, a dangling one; the entry file or the root through a link.
  let entryPath = entry
  // Imports through links name types no other import names: two imports of one name is another mistake (duplicate-import).
  const free = targets.map((_, j) => j).filter((j) => !uses.includes(j))
  if (r.chance(0.25)) {
    const kind = r.int(5)
    if (kind === 0 && free.length) {
      // A link to the directory of a target, and an import through it.
      const j = r.pick(free)
      const lnk = at(entryDir, "lnk")
      if (link(lnk, relative(entryDir, dirname(targets[j]!) + "/_").replace(/\/_$/, "").replace(/^\.\//, "") || ".")) {
        entryLines.push(`import ./lnk/${targets[j]!.split("/").pop()} (T${j + 1})`)
        uses.push(j)
        suspects++
      }
    } else if (kind === 1 && free.length) {
      const j = r.pick(free)
      if (link(at(entryDir, "l.schema.haus"), relative(entryDir, targets[j]!).replace(/^\.\//, "") + ".schema.haus")) {
        entryLines.push(`import ./l (T${j + 1})`)
        uses.push(j)
        suspects++
      }
    } else if (kind === 2) {
      if (link(at(entryDir, "gone.schema.haus"), "nowhere.schema.haus")) {
        entryLines.push("import ./gone (G)")
        suspects++
      }
    } else if (kind === 3) {
      // The entry file is a link: it is resolved to its real path once, at the start.
      if (link(at(entryDir, "entry.schema.haus"), `${entryName}.schema.haus`)) entryPath = at(entryDir, "entry.schema.haus")
    } else if (link("cur",entryDir.split("/").length === 1 ? entryDir : relative("", entryDir).replace(/^\.\//, ""))) {
      entryPath = `cur/${entryName}.schema.haus`
    }
  }
  // A package's directory with a schema file next to its schema.haus: importing it is package-path.
  if (r.chance(0.06)) {
    const dir = at(r.pick([entryDir, parent]), "vendor")
    if (claim(`${dir}/package.haus`) && claim(`${dir}/schema.haus`) && claim(`${dir}/extra.schema.haus`)) {
      files.push({ kind: "Package", dir, schema: "type P = Int" })
      files.push({ kind: "File", path: `${dir}/extra.schema.haus`, text: "type E = Int" })
      entryLines.push(`import ${relative(entryDir, `${dir}/extra`)} (E)`)
      suspects++
    }
  }
  // A directory where a file should be.
  if (r.chance(0.04) && claim(at(entryDir, "d.schema.haus/inner.txt"))) {
    files.push({ kind: "File", path: at(entryDir, "d.schema.haus/inner.txt"), text: "a directory" })
    entryLines.push("import ./d (D)")
    suspects++
  }
  entryLines.push(`type Root = { ${uses.map((j) => `f${j + 1}: T${j + 1}`).join(", ") || "n: Int"} }`)
  texts.set(entry.replace(/\.schema\.haus$/, ""), entryLines)
  for (const [t, lines] of texts) files.unshift({ kind: "File", path: `${t}.schema.haus`, text: lines.join("\n") + "\n" })

  // The root option: an ancestor of the entry file, sometimes not one, sometimes through a link.
  let rootDir: string | undefined
  const x = r.next()
  const ancestors = entryDir.split("/").map((_, i, a) => a.slice(0, i + 1).join("/"))
  if (x < 0.45) rootDir = ancestors[0]
  else if (x < 0.6) rootDir = r.pick(ancestors)
  else if (x < 0.65) (rootDir = r.pick(["outside", at(entryDir, "sub"), "elsewhere"])), suspects++
  else if (x < 0.72 && link("ws", ancestors[0]!)) rootDir = "ws"
  const top = rootDir === "ws" ? ancestors[0]! : (rootDir ?? entryDir)
  suspects += reached.filter((t) => !t.startsWith(`${top}/`)).length
  return { files, entry: entryPath, ...(rootDir === undefined ? {} : { rootDir }), suspects }
}

// ── for Lean, and smaller ────────────────────────────────────

/** The case in the package suite's format (test-suite/README.md), for Lean. */
export function leanCase(c: ImportCase, n: number): string {
  const q = (s: string) => JSON.stringify(s)
  const entries = c.files.map((e) =>
    e.kind === "File" ? `File(${q(e.path)}, ${q(e.text)})`
    : e.kind === "Link" ? `Link(${q(e.path)}, ${q(e.target)})`
    : `Package(${q(e.dir)}, "@acme/p", "1.0.0", ${q(e.schema)})`)
  // A root option that is a directory of its own: Lean's tree has only what its entries make.
  if (c.rootDir !== undefined && !c.files.some((e) => (e.kind === "File" && e.path.startsWith(c.rootDir + "/")) || (e.kind === "Link" && e.path === c.rootDir)))
    entries.push(`File(${q(`${c.rootDir}/.keep`)}, "")`)
  const rootDir = c.rootDir === undefined ? "" : `rootDir: ${q(c.rootDir)}, `
  return `Case { name: "c${n}", ${rootDir}files: [${entries.join(", ")}], root: ${q(c.entry)}, mode: Explicit {}, expect: Ok { packages: [] } },\n`
}

/** Smaller cases: an entry of the tree or a line of a file removed, the root option dropped. */
export const smallerImports = (c: ImportCase): ImportCase[] => {
  const out: ImportCase[] = []
  c.files.forEach((e, i) => {
    if (e.kind === "File" && e.path === c.entry) return
    out.push({ ...c, files: c.files.filter((_, j) => j !== i) })
  })
  c.files.forEach((e, i) => {
    if (e.kind !== "File") return
    const lines = e.text.split("\n").filter((l) => l !== "")
    lines.forEach((_, k) => out.push({ ...c, files: c.files.map((f, j) => (j === i ? { ...e, text: lines.filter((_, m) => m !== k).join("\n") + "\n" } : f)) }))
  })
  if (c.rootDir !== undefined) {
    const { rootDir: _, ...rest } = c
    out.push(rest)
  }
  return out
}
