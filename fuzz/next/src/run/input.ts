/** The files that a runner reads its cases from. */
import { Array, Data, Effect, FileSystem, Path, type PlatformError, String } from "effect"

export type Batch<Case> = Array.NonEmptyReadonlyArray<Case>

/** How cases are written for a runner. Runners with the same input (the same object) share the files of a batch. */
export type Input<Case> =
  | { readonly _tag: "Lines"; readonly line: (c: Case) => string }
  | { readonly _tag: "Files"; readonly bytes: (c: Case) => Uint8Array }
  /** A folder of texts by their names, which the whole batch decides on. */
  | { readonly _tag: "Folder"; readonly texts: (cases: Batch<Case>) => ReadonlyArray<readonly [name: string, text: string]> }
  /** A tree of files for each case, in a folder of its own under the system's one for temporary files, and a line that knows where it is. */
  | { readonly _tag: "Trees"; readonly entries: (c: Case) => ReadonlyArray<TreeEntry>; readonly line: (c: Case, folder: string) => string }

/** What is at a path of a tree: a file with a text, or with so many spaces; a folder; or a symbolic link. The folders on the way are made. */
export type TreeEntry = { readonly path: string } & ({ readonly text: string } | { readonly spaces: number } | { readonly folder: true } | { readonly link: string })

interface InputDefinition extends Data.TaggedEnum.WithGenerics<1> {
  readonly taggedEnum: Input<this["A"]>
}
export const Input = Data.taggedEnum<InputDefinition>()

/** The names the runners of `DIR N` expect: 00000.haus, 00001.haus, … */
const fileName = (i: number): string => `${String.padStart(5, "0")(`${i}`)}.haus`

/** Writes the cases to `path`: one file with a line for each, or a folder with files. */
export const writeCases = <Case>(input: Input<Case>, cases: Batch<Case>, path: string): Effect.Effect<void, PlatformError.PlatformError, FileSystem.FileSystem | Path.Path> =>
  Effect.gen(function* () {
    const fs = yield* FileSystem.FileSystem
    const { dirname, join } = yield* Path.Path
    const folder = <A>(files: ReadonlyArray<A>, write: (file: A, i: number) => Effect.Effect<void, PlatformError.PlatformError>) =>
      Effect.andThen(fs.makeDirectory(path, { recursive: true }), Effect.forEach(files, write, { concurrency: 64, discard: true }))
    const entry = Effect.fn("entry")(function* (tree: string, e: TreeEntry) {
      const at = join(tree, e.path)
      yield* fs.makeDirectory("folder" in e ? at : dirname(at), { recursive: true })
      if ("text" in e) yield* fs.writeFileString(at, e.text)
      if ("spaces" in e) yield* fs.writeFileString(at, String.repeat(e.spaces)(" "))
      if ("link" in e) yield* fs.symlink(e.link, at)
    })
    yield* Input.$match(input, {
      Lines: ({ line }) => fs.writeFileString(path, Array.join(Array.map(cases, (c) => `${line(c)}\n`), "")),
      Files: ({ bytes }) => folder(cases, (c, i) => fs.writeFile(join(path, fileName(i)), bytes(c))),
      Folder: ({ texts }) => folder(texts(cases), ([name, text]) => fs.writeFileString(join(path, name), text)),
      // A new folder each time, which nothing here deletes: the system does.
      Trees: ({ entries, line }) =>
        Effect.gen(function* () {
          const trees = yield* fs.makeTempDirectory({ prefix: "haus-trees-" })
          const lines = yield* Effect.forEach(cases, (c, i) => Effect.as(Effect.forEach(entries(c), (e) => entry(join(trees, `${i}`), e), { discard: true, concurrency: 1 }), line(c, join(trees, `${i}`))), { concurrency: 32 })
          yield* fs.writeFileString(path, Array.join(Array.map(lines, (l) => `${l}\n`), ""))
        }),
    })
  })
