/**
 * `std/uuid` with Effect: a standard module, built in with its rule (in its
 * schema: RFC 9562's text form in lowercase), and a codec for a host type.
 *
 *   import { uuidAsString } from "@haus-fmt/effect/uuid"
 *
 *   const user = yield* Haus.decode(schemas.User, uuidAsString)(text)   // user.id: "0190c7a8-…"
 *
 * The rule is checked whatever the codecs (an uppercase UUID fails with
 * `rule-rejected`, also when encoding one); the codec only chooses the host
 * type: a `Uuid` is its text. The text is the UUID's one spelling, so the
 * codec keeps the value (spec §13.4).
 */
import { UUID_ID } from "@haus-fmt/haus/uuid"
import { Effect, Schema, SchemaTransformation } from "effect"
import { codecs, CodecTypeId, type Codec } from "./codec.js"

export { UUID_ID }

/** A UUID, as its text. */
export type Uuid = string

/** A `Uuid` as its schema decodes it, without the codec. */
interface Tagged {
  readonly _tag: "Uuid"
  readonly values: readonly [text: string]
}

const asText: Codec<{ readonly [UUID_ID]: Uuid }, typeof UUID_ID> = {
  [CodecTypeId]: [{
    id: UUID_ID,
    apply: (base) =>
      (base as Schema.Codec<Tagged>).pipe(
        Schema.decodeTo(
          Schema.String,
          SchemaTransformation.transformEffect({
            decode: (u: Tagged) => Effect.succeed(u.values[0]),
            encode: (text: string) => Effect.succeed({ _tag: "Uuid" as const, values: [text] as const }),
          }),
        ),
      ),
  }],
}

/**
 * A codec group: every `Uuid`, inside imported packages too, as its text.
 * A group: a schema without a `Uuid` takes it too.
 */
export const uuidAsString = codecs(asText)
