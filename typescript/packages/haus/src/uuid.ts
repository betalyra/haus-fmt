/**
 * `std/uuid` (a standard module, built in, core §13.2): universally unique
 * identifiers. Its schema gives `Uuid` its rule: RFC 9562's text form in
 * lowercase, 8-4-4-4-12, any version.
 *
 *   import std/uuid (Uuid)                                     // in the schema file
 *
 *   import { Uuid } from "@haus-fmt/haus/uuid"
 *   Schema.decode(schema, Uuid)(`Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")`)   // "0190c7a8-…" (branded Uuid)
 *   Uuid.make("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")                             // Result<Uuid, HausEncodeError>
 */
import { isUuid, makeUuid, type BrandedCompanion, type Uuid as UuidType } from "./host.js"
import { Type, type Host, type TypeLambda } from "./types.js"

/** The id of the module's type (spec §13.3, "Identity"). */
export const UUID_ID = "std/uuid#Uuid"

/** A UUID as decoded: its RFC 9562 lowercase text in a zero-cost branded string. */
export type Uuid = UuidType

export interface Uuid$ extends TypeLambda {
  readonly type: Host<this["hosts"], typeof UUID_ID, Uuid>
}

/** The handle of `std/uuid#Uuid`, with strict `Uuid.make(text)` and `Uuid.is(u)`. */
export const Uuid: Type<Uuid$, typeof UUID_ID> & BrandedCompanion<Uuid> = Object.freeze({
  ...Type.make<Uuid$, typeof UUID_ID>(UUID_ID),
  make: makeUuid,
  is: isUuid,
})
