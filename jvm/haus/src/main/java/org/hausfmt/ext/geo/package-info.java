/**
 * Codecs for the types of the official package {@code @haus-fmt/geo} (extensions/geo): {@link
 * org.hausfmt.ext.geo.LatLng}, a point, and {@link org.hausfmt.ext.geo.BBox}, a box, in degrees of
 * WGS 84, latitude first.
 *
 * <p>The package is built into this library, with its rule {@code wgs84} of both types, on the
 * decoded floats (extensions/geo/rules/wgs84.md): −90 ≤ lat ≤ 90 and −180 ≤ lng ≤ 180, so NaN and
 * the infinities are rejected, and a box's south-west corner is not north of its north-east one.
 * Every schema that imports the package checks it before any codec; these codecs only choose the
 * host types. Negative zero is kept, and nothing is normalised.
 */
package org.hausfmt.ext.geo;
