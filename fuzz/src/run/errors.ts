/** What can go wrong with the call or the machine. None of it is about a case: the run stops, and is not green. */
import { Array, Runtime, Schema } from "effect"
import { Failure } from "../core/answer.ts"

/** Files of the runners that aren't there: all of them, before anything is run. */
export class MissingFiles extends Schema.TaggedError<MissingFiles, { readonly brand: unique symbol }>()("MissingFiles", {
  files: Schema.Array(Schema.String),
}) {
  override get message() {
    return `${Array.join(this.files, ", ")} (sh fuzz/build.sh builds the runners)`
  }
}

/** The system can't run the program at all. */
export class CannotStart extends Schema.TaggedError<CannotStart, { readonly brand: unique symbol }>()("CannotStart", {
  message: Schema.String,
}) {}

/** Another run writes to the folder: the two would read each other's cases. */
export class FolderInUse extends Schema.TaggedError<FolderInUse, { readonly brand: unique symbol }>()("FolderInUse", {
  message: Schema.String,
}) {}

/** `--runners` names one that isn't there, or none to compare with Lean. */
export class UnknownRunner extends Schema.TaggedError<UnknownRunner, { readonly brand: unique symbol }>()("UnknownRunner", {
  message: Schema.String,
}) {}

/** HAUS_FUZZ_BROKEN is set, but breaks no runner. */
export class NothingBroken extends Schema.TaggedError<NothingBroken, { readonly brand: unique symbol }>()("NothingBroken", {
  message: Schema.String,
}) {}

/** A run of a runner failed. This one may be about a case, so it never leaves runner.ts. */
export class RunFailed extends Schema.TaggedError<RunFailed, { readonly brand: unique symbol }>()("RunFailed", {
  failure: Failure,
}) {}

/** The run isn't green. Why has been printed by then, so this only sets the exit code. */
export class NotGreen extends Schema.TaggedError<NotGreen, { readonly brand: unique symbol }>()("NotGreen", {
  complaints: Schema.Array(Schema.String),
}) {
  override readonly [Runtime.errorReported] = false
}
