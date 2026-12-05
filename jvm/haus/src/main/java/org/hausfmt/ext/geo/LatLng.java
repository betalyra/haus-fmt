package org.hausfmt.ext.geo;

/**
 * A point: {@code LatLng(38.7223, -9.1393)} is Lisbon. Any doubles can be held; the type's rule
 * is checked when it is encoded with a schema.
 *
 * @param lat the latitude in degrees, −90 to 90 for the type's rule
 * @param lng the longitude in degrees, −180 to 180 for the type's rule
 */
public record LatLng(double lat, double lng) {}
