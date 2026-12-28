/** The modes on haus text: the parsers, the stream readers and the canonical form. The cases are the old fuzzer's: its generator and its list, unchanged. */
import { Array, Effect, FileSystem, Formatter, Iterable, Option, Order, Path, pipe, String } from "effect"
import { Hex } from "effect/encoding"
import { input, Rng } from "../../../src/generate.ts"
import { shortTexts } from "../../../src/short-texts.ts"
import { cuts } from "../core/shrink.ts"
import { type Mode, NO_MORE } from "../run/fuzz.ts"

const SUITE = `${import.meta.dirname}/../../../../test-suite`

/** The files of these folders of the suite, by folder and name: the generator starts some cases from one of them. */
export const suiteFiles = Effect.fn("suiteFiles")(function* (folders: ReadonlyArray<string>) {
  const fs = yield* FileSystem.FileSystem
  const { join } = yield* Path.Path
  const files = yield* Effect.forEach(folders, (folder) =>
    Effect.map(fs.readDirectory(join(SUITE, folder)), (names) =>
      pipe(names, Array.filter(String.endsWith(".haus")), Array.sort(Order.String), Array.map((name) => join(SUITE, folder, name)))), { concurrency: 1 })
  return yield* Effect.forEach(Array.flatten(files), (file) => fs.readFile(file), { concurrency: 1 })
})

const decode = Option.liftThrowable((bytes: Uint8Array) => new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes))

/** The text as a JSON string; bytes that aren't UTF-8 in hex, and then as a text with marks for them. */
export const showText = (bytes: Uint8Array): string =>
  Option.match(decode(bytes), {
    onSome: (text) => Formatter.formatJson(text),
    onNone: () => `x"${Hex.encode(bytes)}" (${Formatter.formatJson(new TextDecoder().decode(bytes))})`,
  })

const mode = (name: string, seeds: ReadonlyArray<Uint8Array>): Mode<Uint8Array> => ({
  name,
  listed: [],
  // The old generator draws from a random generator with a state: to read the cases a second time, ask for them again.
  random: (seed) => {
    const rng = new Rng(seed)
    return Iterable.makeBy(() => input(rng, seeds))
  },
  show: showText,
  kind: () => "haus text",
  again: Array.of,
  ...NO_MORE,
  smaller: (bytes) => Array.map(cuts(Array.fromIterable(bytes)), (some) => Uint8Array.from(some)),
})

const seedFolders = ["valid", "invalid"]

export const canonicalMode = Effect.map(suiteFiles(seedFolders), (seeds) => mode("canonical", seeds))

/** `list`: with the complete list of short texts. */
export const parserMode = (list: boolean) => Effect.map(suiteFiles(seedFolders), (seeds): Mode<Uint8Array> => ({ ...mode("parser", seeds), listed: list ? shortTexts() : [] }))

/** Runners cut a text into pieces of sizes that depend on its place in the batch, in one of so many ways. */
const WAYS_TO_CUT = 7

export const streamMode = (list: boolean) =>
  Effect.map(parserMode(list), (parser): Mode<Uint8Array> => ({ ...parser, name: "stream", again: (text) => Array.replicate(text, WAYS_TO_CUT) }))
