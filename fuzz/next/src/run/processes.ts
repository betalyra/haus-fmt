/** Processes that aren't ours. Effect only knows those it has started itself, so this asks Node, and no other file does. */
import { Context, Effect, Layer, Predicate } from "effect"

interface ProcessesShape {
  /** The process this program runs in. */
  readonly self: number
  readonly isAlive: (pid: number) => Effect.Effect<boolean>
}

/** EPERM: the process is there, and someone else's. */
const isDenied = (e: unknown): boolean => Predicate.hasProperty(e, "code") && e.code === "EPERM"

/** Signal 0 is never delivered: it only asks whether it could be. */
const isAlive = (pid: number): Effect.Effect<boolean> =>
  Effect.try({
    try: () => process.kill(pid, 0),
    catch: isDenied,
  }).pipe(
    Effect.match({
      onSuccess: () => true,
      onFailure: (denied) => denied,
    }),
  )

export class Processes extends Context.Service<Processes, ProcessesShape>()("haus-fuzz-next/run/processes") {
  static readonly layerNode = Layer.sync(Processes, () => Processes.of({ self: process.pid, isAlive }))
}
