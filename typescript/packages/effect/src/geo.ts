/**
 * `@haus-fmt/geo` with Effect: the official package, built into every
 * compile with its rules (in its schema: latitudes and longitudes in range,
 * a box's south edge not north of its north edge), and a codec for host
 * types.
 *
 *   import { wgs84Types } from "@haus-fmt/effect/geo"
 *
 *   const trip = yield* Haus.decode(schemas.Trip, wgs84Types)(text)   // trip.to: LatLng
 *
 * The rules are checked whatever the codecs (`LatLng(91, 0)` fails with
 * `rule-rejected`); the codecs give the types `LatLng` and `BBox` below and
 * keep the value (spec §13.4): the floats as decoded, `-0` included.
 */
import { BBOX_ID, geo, LATLNG_ID } from "@haus-fmt/haus/geo"
import { codecs, CodecTypeId, type Codec } from "./codec.js"

export { BBOX_ID, geo, LATLNG_ID }

/** A point, latitude first, in degrees. */
export interface LatLng {
  readonly _tag: "LatLng"
  readonly values: readonly [lat: number, lng: number]
}

/** A box from its south-west corner to its north-east corner. */
export interface BBox {
  readonly _tag: "BBox"
  readonly values: readonly [sw: LatLng, ne: LatLng]
}

// The values as decoded, typed: the rules, checked before, carry the ranges.
const latLng: Codec<{ readonly [LATLNG_ID]: LatLng }, typeof LATLNG_ID> = { [CodecTypeId]: [{ id: LATLNG_ID, apply: (base) => base }] }
const bbox: Codec<{ readonly [BBOX_ID]: BBox }, typeof BBOX_ID> = { [CodecTypeId]: [{ id: BBOX_ID, apply: (base) => base }] }

/**
 * A codec group: `LatLng` and `BBox` wherever they occur, inside imported
 * packages too, as the types above. A group: a schema with only one of the
 * types takes it too.
 */
export const wgs84Types = codecs(latLng, bbox)
