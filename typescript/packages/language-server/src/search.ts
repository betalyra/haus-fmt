/**
 * Looking through a workspace folder for its schema files, to offer their
 * types. Only names are read here, never through a link, and never outside
 * the folder. The data file's own directories come first, then the folder
 * level by level, so that a limit cuts off what is farthest away.
 */
import { lstatSync, opendirSync } from "node:fs"
import { dirname, join, relative, sep } from "node:path"

/** What one look through a folder may cost. */
export const SEARCH_LIMITS = {
  /** Names of files and directories. */
  entries: 50_000,
  /** Schema files. */
  schemas: 200,
} as const

/** Directories with copies and results of a build, not a project's own schemas. Those with a `.` first are skipped too. */
const SKIPPED: ReadonlySet<string> = new Set(["node_modules", "target", "dist", "build", "out", "_build", "zig-out", "__pycache__"])
const skipped = (name: string): boolean => name.startsWith(".") || SKIPPED.has(name)

export interface Found {
  /** The paths of the schema files. */
  readonly schemas: readonly string[]
  /** A limit was reached: there may be more. */
  readonly partial: boolean
}

/** The directories from `near` up to `folder`; none if one of them is skipped or a link. */
function upTo(folder: string, near: string): string[] {
  const names = relative(folder, near).split(sep).filter((n) => n !== "")
  const dirs = [folder]
  for (const name of names) {
    const dir = join(dirs[dirs.length - 1]!, name)
    if (skipped(name) || lstatSync(dir, { throwIfNoEntry: false })?.isDirectory() !== true) break
    dirs.push(dir)
  }
  return dirs.reverse()
}

/** The schema files of `folder`, those around the file `near` first. Pauses (yields) between directories and in long ones. */
export function* searchSchemas(folder: string, near: string | undefined, limits: { readonly entries: number; readonly schemas: number } = SEARCH_LIMITS): Generator<void, Found, void> {
  const queue = near === undefined ? [folder] : upTo(folder, dirname(near))
  const met = new Set(queue)
  const schemas: string[] = []
  let entries = 0
  for (let i = 0; i < queue.length; i++) {
    yield
    let dir
    try {
      dir = opendirSync(queue[i]!)
    } catch {
      continue // not ours to read, or gone
    }
    try {
      for (let e = dir.readSync(); e !== null; e = dir.readSync()) {
        if (++entries > limits.entries) return { schemas, partial: true }
        if (entries % 1000 === 0) yield
        const path = join(queue[i]!, e.name)
        if (e.isDirectory()) {
          if (skipped(e.name) || met.has(path)) continue
          met.add(path)
          queue.push(path)
        } else if (e.isFile() && e.name.endsWith(".schema.haus")) {
          if (schemas.length >= limits.schemas) return { schemas, partial: true }
          schemas.push(path)
        }
      }
    } catch {
      // The directory went away while it was read.
    } finally {
      dir.closeSync()
    }
  }
  return { schemas, partial: false }
}
