/**
 * Reading schema files and packages through Effect's `FileSystem` (core
 * §13.3, packages.md §2). The read itself is `@haus-fmt/haus`'s walk, the
 * same for every file access; this module answers its requests with
 * `FileSystem`, with the checks a real file system needs, as `nodeFiles` of
 * `@haus-fmt/haus/node` makes them:
 *
 * - Every file read is a regular file: `lstat` it, open it without following
 *   a link at its last name (`noFollow`; where the platform has none, as on
 *   Windows, the comparison with `lstat` stands in for it), check on the open
 *   handle that it is the regular file `lstat` saw (device and inode), and
 *   read from the handle, at most `limit + 1` bytes.
 * - `kind` is `lstat`'s (a link is a link), `realPath` is `realPath`'s.
 * - Paths are given with `/` (Windows' `\` turned into `/`).
 *
 * Provide a `FileSystem`: `NodeFileSystem.layer` (`@effect/platform-node`),
 * `BunFileSystem.layer` (`@effect/platform-bun`), or one of your own.
 */
import { slashes, type FileKind, type FileRequest, type HausError, type Result as CoreResult, type Walk } from "@haus-fmt/haus/internal"
import { Effect, FileSystem, Option, type PlatformError } from "effect"

type Tag = PlatformError.SystemErrorTag

/** `self`, the platform's failures with one of `tags` as `fallback`. */
const unless = <A, B, R>(self: Effect.Effect<A, PlatformError.PlatformError, R>, tags: ReadonlyArray<Tag>, fallback: B): Effect.Effect<A | B, PlatformError.PlatformError, R> =>
  self.pipe(Effect.catchIf((e) => e.reason._tag !== "BadArgument" && tags.includes(e.reason._tag), () => Effect.succeed(fallback)))

const kindOf = (info: FileSystem.File.Info): FileKind =>
  info.type === "SymbolicLink" ? "link" : info.type === "File" ? "file" : info.type === "Directory" ? "directory" : "other"

/** What is at `path`, its last name not followed (`lstat`). */
const kind = (fs: FileSystem.FileSystem, path: string): Effect.Effect<FileKind | undefined, PlatformError.PlatformError> =>
  unless(unless(Effect.map(fs.lstat(path), kindOf), ["NotFound", "BadResource"], undefined), ["PermissionDenied"], "other" as const)

/** Open `path` for reading without following a link at its last name; where the platform can't (Windows), as it is. */
const openNoFollow = (fs: FileSystem.FileSystem, path: string) =>
  fs.open(path, { flag: "r", noFollow: true }).pipe(Effect.catchIf((e) => e.reason._tag === "BadArgument", () => fs.open(path, { flag: "r" })))

/** The bytes of the regular file at `path` (the one `lstat` saw), at most `limit + 1` of them; undefined when there is none. */
const read = (fs: FileSystem.FileSystem, path: string, limit: number): Effect.Effect<Uint8Array | undefined, PlatformError.PlatformError> =>
  Effect.scoped(Effect.gen(function* () {
    const before = yield* unless(fs.lstat(path), ["NotFound", "BadResource", "PermissionDenied"], undefined)
    if (before === undefined || before.type !== "File") return undefined
    const file = yield* unless(openNoFollow(fs, path), ["NotFound", "BadResource", "PermissionDenied"], undefined)
    if (file === undefined) return undefined
    const after = yield* file.stat
    if (after.type !== "File" || after.dev !== before.dev || Option.getOrUndefined(after.ino) !== Option.getOrUndefined(before.ino)) return undefined
    const chunks: Uint8Array[] = []
    let total = 0
    while (total <= limit) {
      const chunk = yield* file.readAlloc(Math.min(64 * 1024, limit + 1 - total))
      if (Option.isNone(chunk) || chunk.value.length === 0) break
      chunks.push(chunk.value)
      total += chunk.value.length
    }
    const bytes = new Uint8Array(total)
    let at = 0
    for (const c of chunks) {
      bytes.set(c, at)
      at += c.length
    }
    return bytes
  }))

/** The answer of `fs` to one request of a walk. */
const answer = (fs: FileSystem.FileSystem, r: FileRequest): Effect.Effect<unknown, PlatformError.PlatformError> => {
  switch (r.op) {
    case "read":
      return read(fs, r.path, r.limit)
    case "list":
      return Effect.orElseSucceed(fs.readDirectory(r.path), () => undefined)
    case "kind":
      return kind(fs, r.path)
    case "realPath":
      return unless(Effect.map(fs.realPath(r.path), slashes), ["NotFound", "BadResource"], undefined)
  }
}

/** The working directory, as `FileSystem` sees it (`/` when it can't say). */
export const workingDirectory: Effect.Effect<string, never, FileSystem.FileSystem> = Effect.gen(function* () {
  const fs = yield* FileSystem.FileSystem
  return yield* Effect.orElseSucceed(Effect.map(fs.realPath("."), slashes), () => "/")
})

/** Run a walk of `@haus-fmt/haus` on `FileSystem`: each request answered, a failure of the platform thrown into the walk. */
export const runWalk = <A>(walk: Walk<A>): Effect.Effect<CoreResult<A, HausError>, never, FileSystem.FileSystem> =>
  Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem
    let step = walk.next()
    while (step.done !== true) {
      const got = yield* Effect.result(answer(fs, step.value))
      step = got._tag === "Success" ? walk.next(got.success) : walk.throw(new Error(got.failure.message))
    }
    return step.value
  })
