/**
 * `std/uuid` (a standard module, built in, core §13.2): universally unique
 * identifiers. Its schema gives `Uuid` its rule: RFC 9562's text form in
 * lowercase, 8-4-4-4-12, any version.
 *
 *   import std/uuid (Uuid)                                     // in the schema file
 *
 *   import { Uuid } from "@haus-fmt/haus/uuid"
 *   Schema.decode(schema, Uuid)(`Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")`)   // { _tag: "Uuid", values: ["0190c7a8-…"] }
 *
 * A codec can make it its text: `Codec.make(Uuid, { decode: (u) => Result.succeed(u.values[0]), encode: … })`.
 */
import { Type, type Host, type TypeLambda } from "./types.js"

/** The id of the module's type (spec §13.3, "Identity"). */
export const UUID_ID = "std/uuid#Uuid"

/** A UUID as decoded: `Uuid("…")`, its text checked by its rule. */
export type Uuid<H = {}> = {
  readonly _tag: "Uuid"
  readonly values: readonly [text: Host<H, "prelude#String", string>]
}

export interface Uuid$ extends TypeLambda {
  readonly type: Host<this["hosts"], typeof UUID_ID, Uuid<this["hosts"]>>
}

/** The handle of `std/uuid#Uuid`. */
export const Uuid: Type<Uuid$, typeof UUID_ID> = Type.make(UUID_ID)
