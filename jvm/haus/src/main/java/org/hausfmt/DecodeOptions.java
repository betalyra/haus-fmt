package org.hausfmt;

import java.util.Objects;

/**
 * How values are decoded and encoded with a schema type. The codecs are the schema's ({@link
 * Schema#withCodec}).
 *
 * @param limits the limits of the reader (spec §7): the depth limit, and the limits raw values
 *     (an {@code Any}, an unknown tag) are checked against
 */
public record DecodeOptions(Limits limits) {
  /** The default limits. */
  public static final DecodeOptions DEFAULT = new DecodeOptions(Limits.DEFAULT);

  /** Options; the limits may not be null. */
  public DecodeOptions {
    Objects.requireNonNull(limits, "limits");
  }

  /** These options with other limits. */
  public DecodeOptions withLimits(Limits value) {
    return new DecodeOptions(value);
  }
}
