/**
 * Retired: `@haus-fmt/geo` is built into `@haus-fmt/haus` (import
 * `@haus-fmt/haus/geo`), its rules in its schema; with Effect,
 * `@haus-fmt/effect/geo`. This module is no longer published.
 */
import { BBOX_ID, LATLNG_ID } from "@haus-fmt/haus/geo"

export { BBOX_ID, LATLNG_ID }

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
