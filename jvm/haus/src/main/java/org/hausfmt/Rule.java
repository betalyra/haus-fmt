package org.hausfmt;

import java.util.Optional;

/**
 * The implementation of a package's rule for one type (spec/packages.md §6): which of the values
 * the type's schema accepts are values of the type. A package's manifest names its rules ({@code
 * rules: { "Code": "iso" }}); the official packages' rules are built in, and a program supplies the
 * rules of other packages with {@link SchemaPackage#withRule}.
 *
 * <p>A rule is handed the value the type's schema decoded, as a {@link Value}: normalised, and free
 * of codecs. An inner type's codec never changes what it sees (the rule of {@code BBox} sees its
 * corners as decoded {@code LatLng} values, whatever codec the application sets for {@code
 * LatLng}), and it sees the same value when a value is decoded with a {@link SchemaType}, a {@link
 * HausCodec}, or encoded. Kotlin hands it the same {@link Value}, so one implementation serves both.
 * It is checked on every value of the type, before the type's codec, whatever codecs are set, and
 * is turned off only by taking the package shape-only ({@link SchemaPackage#shapeOnly}).
 *
 * <p>It answers with the one reason it rejects the value, for people ({@code "latitude 91 is
 * outside −90 to 90"}), or {@link Optional#empty()} to accept it. A rejection is {@code
 * rule-rejected} at the place of the type, with the type's id ({@link HausException#type()}) and
 * the rule's name ({@link HausException#rule()}); inside a {@code Secret} it is {@code
 * invalid-secret}, and when encoding {@code cannot-encode}. A rule must not keep the value, and an
 * exception it throws is a bug of the rule, passed on as it is.
 *
 * <pre>{@code
 * Rule ulid = v -> v instanceof Value.Text t && t.value().length() == 26
 *     ? Optional.empty()
 *     : Optional.of("an id is 26 characters of Crockford's base 32");
 * }</pre>
 */
@FunctionalInterface
public interface Rule {
  /** Why the rule rejects {@code value}, or empty if it accepts it. */
  Optional<String> check(Value value);
}
