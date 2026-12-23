/**
 * `std/uuid` with Effect: a standard module, built in with its rule (in its
 * schema: RFC 9562's text form in lowercase).
 *
 *   import * as Haus from "@haus-fmt/effect"
 *   import { Uuid } from "@haus-fmt/effect/uuid"
 *
 *   const id = Uuid.make("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")   // Uuid (branded string)
 *   const user = yield* Haus.decode(schemas.User)(text)             // user.id: Uuid
 *
 * The default host type is the exact lowercase text in a branded string
 * (`Schema.brand("std/uuid#Uuid")`): one spelling per value, so nothing is
 * lost (spec §13.4). The rule is always checked (an uppercase UUID fails with
 * `rule-rejected`, also when encoding one).
 */
import { checkUuid } from "@haus-fmt/haus/internal"
import { UUID_ID } from "@haus-fmt/haus/uuid"
import { Schema, SchemaTransformation } from "effect"
import { codecs, CodecTypeId, setId, type Codec, type Named } from "./codec.js"
import { RULE, STRICT, UUID, VALUES, type RuleCheck } from "./convert.js"
import { CODE } from "./errors.js"

export { UUID_ID }

/** A `Uuid` as its schema's encoded shape: `Uuid("…")`. */
interface Tagged {
  readonly _tag: "Uuid"
  readonly values: readonly [text: string]
}

const UuidText = Schema.String.check(
  Schema.makeFilter((s: string) => checkUuid(s) ?? true, { [CODE]: "rule-rejected" }),
).pipe(Schema.brand(UUID_ID))

/** @internal Unwrap a schema-file `std/uuid#Uuid` tagged struct to the default branded `Uuid` string. */
export const unwrapUuid = (base: Schema.Top): Schema.Top =>
  (base as Schema.Codec<Tagged>).pipe(
    Schema.decodeTo(
      UuidText,
      SchemaTransformation.transform({
        decode: (u: Tagged) => u.values[0],
        encode: (text: string) => ({ _tag: "Uuid" as const, values: [text] as const }),
      }),
    ),
  )

const uuidRule: RuleCheck = {
  type: UUID_ID,
  check: (v) =>
    v.kind === "variant" && v.tag === "Uuid" && v.args.length === 1 && v.args[0]?.kind === "string"
      ? checkUuid(v.args[0].value)
      : undefined,
}

const uuidTagged = Schema.TaggedStruct("Uuid", {
  values: Schema.Tuple([Schema.String.annotate({ [STRICT]: true })]),
}).annotate({ [VALUES]: true, [RULE]: uuidRule, [UUID]: true })

/**
 * `Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")` as a branded lowercase string
 * (`Schema.brand("std/uuid#Uuid")`); encodes back to `Uuid("…")`.
 * Use `Uuid.make(text)` to construct one from an exact lowercase UUID string.
 */
export const Uuid = setId(
  uuidTagged.pipe(
    Schema.decodeTo(
      UuidText,
      SchemaTransformation.transform({
        decode: (u: Tagged) => u.values[0],
        encode: (text: string) => ({ _tag: "Uuid" as const, values: [text] as const }),
      }),
    ),
  ),
  UUID_ID,
) as Named<Schema.decodeTo<typeof UuidText, typeof uuidTagged, never, never>, typeof UUID_ID>

/** A UUID, as its RFC 9562 lowercase text in a branded string. */
export type Uuid = typeof Uuid.Type

const asPlainString: Codec<{ readonly [UUID_ID]: string }, typeof UUID_ID> = {
  [CodecTypeId]: [{ id: UUID_ID, apply: (base) => base }],
}

/**
 * @deprecated `Uuid` is already a branded string by default; this codec only
 * widens its static type to a plain `string`.
 */
export const uuidAsString = codecs(asPlainString)
