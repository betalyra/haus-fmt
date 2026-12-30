/** For the programs of this folder: what goes wrong is told on standard error, which the fuzzer shows. */
import { Cause, Console, Effect } from "effect"

export const reported: <A, E, R>(program: Effect.Effect<A, E, R>) => Effect.Effect<A, E, R> = Effect.tapCause((cause) => Console.error(Cause.pretty(cause)))
