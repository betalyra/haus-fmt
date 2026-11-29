package org.hausfmt.ext.money;

import java.util.Objects;

/**
 * A currency code: {@code EUR}. Any string can be held, as a host value can be built from
 * anything; the package's rule {@code iso} is checked when it is encoded with a schema.
 *
 * @param code the code, three letters A–Z for the rule iso
 */
public record Currency(String code) {
  /** A currency; the code may not be null. */
  public Currency {
    Objects.requireNonNull(code, "code");
  }

  /** The code itself: {@code EUR}. */
  @Override
  public String toString() {
    return code;
  }
}
