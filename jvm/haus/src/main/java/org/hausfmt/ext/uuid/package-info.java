/**
 * Codecs for the type of the official package {@code @haus-fmt/uuid} (extensions/uuid): {@code
 * Uuid}, a universally unique identifier, {@code Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")}.
 *
 * <p>The package is built into this library, with its rule {@code rfc9562}: the text form of RFC
 * 9562 in lowercase (extensions/uuid/rules/rfc9562.md), 32 digits 0–9, a–f in groups 8-4-4-4-12,
 * joined by hyphens; any version and variant, the nil and the max UUID too. Every schema that
 * imports the package checks it before any codec. {@link org.hausfmt.ext.uuid.UuidCodecs#TEXT}
 * gives the text, {@link org.hausfmt.ext.uuid.UuidCodecs#UUID} a {@link java.util.UUID}; both keep
 * the value, as the text is the UUID's one spelling.
 *
 * <pre>{@code
 * Schema schema = Schema.load(Path.of("user.schema.haus")).withCodec(UuidCodecs.UUID);
 * }</pre>
 */
package org.hausfmt.ext.uuid;
