/** A fuzzer whose runner hangs, ignores SIGTERM and has a child, to be interrupted from outside: node hanging-main.ts DIR */
// The two modules by themselves: the whole package takes a second longer to load.
import * as NodeRuntime from "@effect/platform-node/NodeRuntime"
import * as NodeServices from "@effect/platform-node/NodeServices"
import { Array, Effect, Layer, Option, Stdio } from "effect"
import { Findings } from "../src/run/findings.ts"
import { fuzz } from "../src/run/fuzz.ts"
import { Processes } from "../src/run/processes.ts"
import { lean, numbers, runner, settings } from "./fakes.ts"

const folder = Layer.unwrap(Effect.gen(function* () {
  const stdio = yield* Stdio.Stdio
  const args = yield* stdio.args
  return Findings.layer(Option.getOrElse(Array.head(args), () => "."))
}))

fuzz(numbers, { judge: lean(), others: [runner("go", "ignores SIGTERM and hangs")] }, settings).pipe(
  Effect.provide(folder.pipe(Layer.provideMerge(Layer.merge(NodeServices.layer, Processes.layerNode)))),
  NodeRuntime.runMain,
)
