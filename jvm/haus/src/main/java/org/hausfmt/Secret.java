package org.hausfmt;

import java.util.Objects;

/**
 * A value that must not end up in logs (spec §15), such as an API key: printed or logged ({@link
 * #toString}) it shows {@code <redacted>}, and {@link #reveal} gives it out. It is the host type of
 * {@code Secret a} for typed decoding; the data is the same as for {@code a}, written in full only
 * by encoding with the schema. Only {@code toString} hides it: a JSON library that serializes an
 * object's fields by reflection, such as Gson, would write the value, so don't hand it one.
 * Decoding without a host type gives a {@link Decoded}, which hides the secrets in it.
 *
 * @param <T> the type of the value
 */
public final class Secret<T> {
  private static final String REDACTED = "<redacted>";

  private final T value;

  private Secret(T value) {
    this.value = Objects.requireNonNull(value, "value");
  }

  /** Wraps a value. */
  public static <T> Secret<T> of(T value) {
    return new Secret<>(value);
  }

  /** The value. */
  public T reveal() {
    return value;
  }

  /** {@code <redacted>}. */
  @Override
  public String toString() {
    return REDACTED;
  }

  /** Whether {@code o} is a secret with an equal value. */
  @Override
  public boolean equals(Object o) {
    return o instanceof Secret && ((Secret<?>) o).value.equals(value);
  }

  /**
   * The same for every secret, as equal ones need: a hash of the value would let anyone who sees it
   * confirm a guess. So don't key a large hash table by secrets.
   */
  @Override
  public int hashCode() {
    return REDACTED.hashCode();
  }
}
