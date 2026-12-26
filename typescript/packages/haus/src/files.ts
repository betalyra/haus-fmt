/**
 * File access for reading schemas (spec §13.3, packages.md §2): reading takes
 * it as an argument, so the same read runs on a file system, over `fetch`,
 * from a database or from memory. `@haus-fmt/haus` itself never touches a
 * file system; `nodeFiles` (`@haus-fmt/haus/node`) is the one for Node and
 * Bun, with the checks only a real file system needs (no link followed at
 * the last name, the file opened is the one looked at, regular files only,
 * no blocking).
 *
 *   const files = Files.fromMap({ "order.schema.haus": text, "shared/address.schema.haus": address })
 *   const sources = await Sources.read("order.schema.haus", files)
 *
 * Paths are `/`-separated (`paths.ts`); relative ones are from `cwd`.
 */
import { basename, dirname, resolve } from "./paths.js"

/** What a path names, its last name not followed (a symbolic link is a `link`). */
export type FileKind = "file" | "directory" | "link" | "other"

/**
 * File access for a read: each method may answer at once or with a Promise.
 * `read` and `list` are all a read needs; a file system adds `kind` and
 * `realPath`, which a store without links can leave out.
 */
export interface Files {
  /**
   * The bytes of the regular file at `path`, or undefined when there is none
   * (nothing there, or not a regular file). A file longer than `limit` bytes
   * may be given cut after `limit + 1` bytes: it is too large either way.
   */
  read(path: string, limit: number): Uint8Array | undefined | Promise<Uint8Array | undefined>
  /**
   * The names in the directory `dir`, or undefined when there is none (the
   * spelling checks of imports). Of a directory with more than `limit`
   * names, `limit + 1` are enough: it has too many either way.
   */
  list(dir: string, limit: number): readonly string[] | undefined | Promise<readonly string[] | undefined>
  /** What is at `path`, its last name not followed; undefined when nothing. Default: from `list`, a store without links. */
  kind?(path: string): FileKind | undefined | Promise<FileKind | undefined>
  /** The real path of `path` (no links, absolute), or undefined when it doesn't exist. Default: `path` itself. */
  realPath?(path: string): string | undefined | Promise<string | undefined>
  /** The directory relative paths are from (absolute). Default: `/`. */
  readonly cwd?: string
}

/** `Files` that answer at once: what `Sources.readSync` takes (`nodeFiles`, `Files.fromMap`). */
export interface FilesSync extends Files {
  read(path: string, limit: number): Uint8Array | undefined
  list(dir: string, limit: number): readonly string[] | undefined
  kind?(path: string): FileKind | undefined
  realPath?(path: string): string | undefined
}

const encoder = new TextEncoder()

/**
 * Files from memory: paths (`/`-separated, from `/`) to their text or bytes.
 * The directories are those the paths name; there are no links.
 *
 *   Files.fromMap({ "order.schema.haus": text, "vendor/acme/package.haus": manifest, "vendor/acme/schema.haus": schema })
 */
const fromMap = (entries: Readonly<Record<string, string | Uint8Array>> | ReadonlyMap<string, string | Uint8Array>): FilesSync => {
  const files = new Map<string, Uint8Array>()
  const dirs = new Map<string, Set<string>>([["/", new Set()]])
  const pairs = entries instanceof Map ? [...entries] : Object.entries(entries as Readonly<Record<string, string | Uint8Array>>)
  for (const [key, content] of pairs) {
    const path = resolve("/", key)
    files.set(path, typeof content === "string" ? encoder.encode(content) : content)
    for (let child = path, dir = dirname(child); dir !== child; child = dir, dir = dirname(dir)) {
      let names = dirs.get(dir)
      if (names === undefined) dirs.set(dir, (names = new Set()))
      names.add(basename(child))
    }
  }
  return Object.freeze({
    read: (path: string) => files.get(resolve("/", path)),
    list: (dir: string) => {
      const names = dirs.get(resolve("/", dir))
      return names === undefined ? undefined : [...names]
    },
    kind: (path: string): FileKind | undefined => {
      const p = resolve("/", path)
      return files.has(p) ? "file" : dirs.has(p) ? "directory" : undefined
    },
  })
}

/** File access: `Files.fromMap` for files from memory (web, tests, a database). */
export const Files = Object.freeze({ fromMap })
