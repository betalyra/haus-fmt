/// <reference types="node" />
/**
 * File access on a real file system, for Node and Bun (`node:fs`): what
 * `Sources.read`, `Sources.readSync`, `readPackage` and `readPackages` take
 * to read schema files and packages from disk. Only this module of
 * `@haus-fmt/haus` touches `node:*`; nothing imports it unless you do.
 *
 *   import { Result, Schema, Sources } from "@haus-fmt/haus"
 *   import { nodeFiles } from "@haus-fmt/haus/node"
 *
 *   const schema = Result.flatMap(await Sources.read("order.schema.haus", nodeFiles), Schema.compile)
 *
 * The read itself (core §13.3: the build's root, spelling, packages, sizes,
 * messages) is the same for every file access; what only a file system needs
 * is done here:
 *
 * - Every file read is a regular file, opened without following a link at
 *   its last name and without blocking (O_NOFOLLOW, O_NONBLOCK, O_NOCTTY),
 *   checked on the open handle (a regular file, the same file as `lstat`
 *   saw: device and inode) and read from it, at most `limit + 1` bytes.
 *   Where O_NOFOLLOW doesn't exist (Windows), the comparison with `lstat`
 *   stands in for it.
 * - `kind` is `lstat`'s (a link is a link), `realPath` is `realpath`'s.
 * - Paths are given with `/` (Windows' `\` turned into `/`).
 */
import { closeSync, constants, fstatSync, lstatSync, opendirSync, openSync, readSync, realpathSync } from "node:fs"
import type { FileKind, FilesSync } from "./files.js"
import { slashes } from "./paths.js"

const NOFOLLOW: number | undefined = constants.O_NOFOLLOW
const NONBLOCK: number = constants.O_NONBLOCK ?? 0
const NOCTTY: number = constants.O_NOCTTY ?? 0

const errno = (e: unknown): string | undefined => (e as NodeJS.ErrnoException | undefined)?.code
const isMissing = (e: unknown): boolean => errno(e) === "ENOENT" || errno(e) === "ENOTDIR"

/** What is at `path`, its last name not followed (`lstat`). */
const kind = (path: string): FileKind | undefined => {
  try {
    const stats = lstatSync(path)
    return stats.isSymbolicLink() ? "link" : stats.isFile() ? "file" : stats.isDirectory() ? "directory" : "other"
  } catch (e) {
    if (isMissing(e)) return undefined
    if (errno(e) === "EACCES" || errno(e) === "EPERM") return "other"
    throw e
  }
}

/**
 * The bytes of the regular file at `path`, at most `limit + 1` of them:
 * `lstat` it, open it with O_NOFOLLOW, O_NONBLOCK and O_NOCTTY, check on the
 * open handle that it is the regular file `lstat` saw (device and inode),
 * then read from the handle. Undefined when there is no regular file there.
 */
const read = (path: string, limit: number): Uint8Array | undefined => {
  let before
  try {
    before = lstatSync(path, { bigint: true })
  } catch (e) {
    if (isMissing(e) || errno(e) === "EACCES" || errno(e) === "EPERM") return undefined
    throw e
  }
  if (!before.isFile()) return undefined
  let fd: number
  try {
    fd = openSync(path, constants.O_RDONLY | (NOFOLLOW ?? 0) | NONBLOCK | NOCTTY)
  } catch (e) {
    const code = errno(e)
    // O_NOFOLLOW on a link: ELOOP (Linux, macOS), EMLINK (FreeBSD), EFTYPE (NetBSD).
    if (isMissing(e) || code === "ELOOP" || code === "EMLINK" || code === "EFTYPE") return undefined
    if (code === "EISDIR" || code === "ENXIO" || code === "EACCES" || code === "EPERM") return undefined
    throw e
  }
  try {
    const stats = fstatSync(fd, { bigint: true })
    if (stats.ino !== before.ino || stats.dev !== before.dev || !stats.isFile()) return undefined
    const chunks: Uint8Array[] = []
    let total = 0
    while (total <= limit) {
      const chunk = new Uint8Array(Math.min(64 * 1024, limit + 1 - total))
      const n = readSync(fd, chunk, 0, chunk.length, null)
      if (n === 0) break
      chunks.push(chunk.subarray(0, n))
      total += n
    }
    const bytes = new Uint8Array(total)
    let at = 0
    for (const chunk of chunks) {
      bytes.set(chunk, at)
      at += chunk.length
    }
    return bytes
  } finally {
    closeSync(fd)
  }
}

/** The names in the directory `dir`, or undefined when it can't be listed. */
const list = (dir: string): readonly string[] | undefined => {
  try {
    const d = opendirSync(dir)
    try {
      const names: string[] = []
      for (let e = d.readSync(); e !== null; e = d.readSync()) names.push(e.name)
      return names
    } finally {
      d.closeSync()
    }
  } catch {
    return undefined
  }
}

/** The real path of `path`, or undefined when it doesn't exist (or can't be resolved: a loop of links). */
const realPath = (path: string): string | undefined => {
  try {
    return slashes(realpathSync(path))
  } catch (e) {
    if (isMissing(e) || errno(e) === "ELOOP") return undefined
    throw e
  }
}

/**
 * The file system of Node and Bun as file access for reading schemas, with
 * the checks of core §13.3 a real file system needs. It answers at once, so
 * `Sources.readSync` takes it too. Relative paths are from the working
 * directory.
 */
export const nodeFiles: FilesSync = Object.freeze({
  read,
  list,
  kind,
  realPath,
  get cwd() {
    return slashes(process.cwd())
  },
})
