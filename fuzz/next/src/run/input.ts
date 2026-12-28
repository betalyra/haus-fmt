/** The files that a runner reads its cases from. */
import { Array, Data, Effect, FileSystem, Path, type PlatformError, String } from "effect"

export type Batch<Case> = Array.NonEmptyReadonlyArray<Case>

/** How cases are written for a runner. Runners with the same input (the same object) share the files of a batch. */
export type Input<Case> =
  | { readonly _tag: "Lines"; readonly line: (c: Case) => string }
  | { readonly _tag: "Files"; readonly bytes: (c: Case) => Uint8Array }
  /** A folder of texts by their names, which the whole batch decides on. */
  | { readonly _tag: "Folder"; readonly texts: (cases: Batch<Case>) => ReadonlyArray<readonly [name: string, text: string]> }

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
    const { join } = yield* Path.Path
    const folder = <A>(files: ReadonlyArray<A>, write: (file: A, i: number) => Effect.Effect<void, PlatformError.PlatformError>) =>
      Effect.andThen(fs.makeDirectory(path, { recursive: true }), Effect.forEach(files, write, { concurrency: 64, discard: true }))
    yield* Input.$match(input, {
      Lines: ({ line }) => fs.writeFileString(path, Array.join(Array.map(cases, (c) => `${line(c)}\n`), "")),
      Files: ({ bytes }) => folder(cases, (c, i) => fs.writeFile(join(path, fileName(i)), bytes(c))),
      Folder: ({ texts }) => folder(texts(cases), ([name, text]) => fs.writeFileString(join(path, name), text)),
    })
  })
