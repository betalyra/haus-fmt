package org.hausfmt;

import java.util.Objects;

/**
 * How values are decoded and encoded with a schema type. The codecs are the schema's ({@link
 * Schema#withCodec}).
 *
 * @param limits the limits of the reader (spec §7): the depth limit, and the limits raw values
 *     (an {@code Any}, an unknown tag) are checked against
 * @param revealSecrets whether encoding ({@link SchemaType#encode}, {@link SchemaType#toJson},
 *     {@link HausCodec}) writes the value of a {@code Secret} in full (spec §15, "Encoding a
 *     secret"); off by default, when a secret is {@code cannot-encode}, at the secret
 */
public record DecodeOptions(Limits limits, boolean revealSecrets) {
  /** The default limits; secrets are not written. */
  public static final DecodeOptions DEFAULT = new DecodeOptions(Limits.DEFAULT, false);

  /** Options; the limits may not be null. */
  public DecodeOptions {
    Objects.requireNonNull(limits, "limits");
  }

  /** Options with these limits; secrets are not written. */
  public DecodeOptions(Limits limits) {
    this(limits, false);
  }

  /** These options with other limits. */
  public DecodeOptions withLimits(Limits value) {
    return new DecodeOptions(value, revealSecrets);
  }

  /**
   * These options with secrets written in full when encoding, or not ({@code false}, the default):
   * a program that saves a document with a secret in it again (a configuration file) sets it.
   */
  public DecodeOptions withRevealSecrets(boolean value) {
    return new DecodeOptions(limits, value);
  }
}
