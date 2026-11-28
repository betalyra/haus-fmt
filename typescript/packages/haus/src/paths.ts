/**
 * Paths of the read (spec §13.3), with no file system: names separated by
 * `/`. An absolute path starts with `/` or a drive (`C:/`); in one with a
 * drive, `\` separates names too, so a Windows path given to a reader works
 * as it is. A `Files` gives real paths in this form (`nodeFiles` turns
 * Windows' `\` into `/`).
 */

const WINDOWS = /^[A-Za-z]:[\\/]/
const ROOT = /^(?:[A-Za-z]:\/|\/)/

/** `path` with `/` for `\` when it is a Windows path (one with a drive). */
export const slashes = (path: string): string => (WINDOWS.test(path) ? path.replaceAll("\\", "/") : path)

/** The root of a normalized path: `/`, `C:/`, or `` for a relative one. */
const rootOf = (path: string): string => ROOT.exec(path)?.[0] ?? ""

export const isAbsolute = (path: string): boolean => rootOf(slashes(path)) !== ""

/** `path` without `.`, `..` (but those above a relative path's start) and empty names. */
export const normalize = (path: string): string => {
  const p = slashes(path)
  const m = ROOT.exec(p)
  const root = rootOf(p)
  const names: string[] = []
  for (const name of p.slice(m === null ? 0 : m[0].length).split("/")) {
    if (name === "" || name === ".") continue
    if (name === "..") {
      if (names.length > 0 && names[names.length - 1] !== "..") names.pop()
      else if (root === "") names.push("..")
      continue
    }
    names.push(name)
  }
  const out = root + names.join("/")
  return out === "" ? "." : out
}

/** The paths joined, each absolute one starting again: `resolve(cwd, path)`. */
export const resolve = (...paths: readonly string[]): string =>
  normalize(paths.reduce((at, p) => (at === "" || isAbsolute(p) ? p : `${at}/${p}`), ""))

/** `dir` and the names under it. */
export const join = (dir: string, ...names: readonly string[]): string => normalize([dir, ...names].join("/"))

export const dirname = (path: string): string => {
  const p = normalize(path)
  const root = rootOf(p)
  if (p === root) return p
  const i = p.lastIndexOf("/")
  if (i < root.length) return root === "" ? "." : root
  return p.slice(0, i)
}

/** The last name of `path` (`` for a root). */
export const basename = (path: string): string => {
  const p = normalize(path)
  return p === rootOf(p) ? "" : p.slice(p.lastIndexOf("/") + 1)
}

/** `to` from `from` (both absolute), `/`-separated; `to` itself when they have other roots (drives). */
export const relative = (from: string, to: string): string => {
  const f = normalize(from)
  const t = normalize(to)
  const root = rootOf(f)
  if (root !== rootOf(t)) return t
  const a = f.slice(root.length).split("/").filter((n) => n !== "")
  const b = t.slice(root.length).split("/").filter((n) => n !== "")
  let i = 0
  while (i < a.length && i < b.length && a[i] === b[i]) i++
  return [...Array<string>(a.length - i).fill(".."), ...b.slice(i)].join("/")
}

/** `path` is `dir` or inside it (both normalized), compared by names. */
export const inside = (dir: string, path: string): boolean => path === dir || path.startsWith(dir.endsWith("/") ? dir : `${dir}/`)
