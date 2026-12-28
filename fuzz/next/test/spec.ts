/** The files of the specification that the tests read. */
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Effect, FileSystem, ManagedRuntime, Path, Result } from "effect"
import { readGrammar } from "../src/grammar/w3c.ts"

const runtime = ManagedRuntime.make(NodeServices.layer)
const spec = (file: string): Promise<string> =>
  runtime.runPromise(Effect.gen(function* () {
    const [fs, path] = [yield* FileSystem.FileSystem, yield* Path.Path]
    return yield* fs.readFileString(path.join(import.meta.dirname, "../../../spec", file))
  }))

export const grammarText = await spec("grammar.ebnf")
export const catalogue = await spec("errors.haus")
export const grammar = Result.getOrThrow(readGrammar(grammarText))
