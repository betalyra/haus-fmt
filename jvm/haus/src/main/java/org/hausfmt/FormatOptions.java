package org.hausfmt;

import java.util.Objects;

/**
 * How text is formatted or values are written (spec §11). Like {@code gofmt}, the layouts have no
 * other options.
 *
 * <pre>{@code FormatOptions.COMPACT}  {@code FormatOptions.PRETTY.withIndent(4).withWidth(100)}</pre>
 *
 * @param layout the layout
 * @param indent spaces per level in the pretty layout, at most {@link #MAX_INDENT}; default 2
 * @param width the line width in code points, which only decides whether a positional payload or a
 *     scalar array fits on one line in the pretty layout; default 80
 * @param limits the limits of the text read by {@link Haus#format}, and the text limit of what is
 *     written ({@link Limits#maxTextLength}): both of each item with {@code stream}. {@link Haus#format}
 *     applies it in every layout, and the writers of values in the pretty layout, whose indentation
 *     can make a text many times longer; the other layouts write every value (spec §11, "Sizes")
 * @param stream whether the file is a stream, in every layout: then every top-level item is
 *     followed by a comma, a single one too, so a log with one entry so far keeps the comma the
 *     next one is appended after (in pretty, the comma counts toward the width). Without it a
 *     single item has no comma; a file of several items, or of none, is written the same either
 *     way. Read by {@link Haus#format} and {@link Haus#writeAll}; {@link Haus#write(Value,
 *     FormatOptions)} writes one value and ignores it. Default false.
 */
public record FormatOptions(Layout layout, int indent, int width, Limits limits, boolean stream) {
  /** The largest indent (spec §11). */
  public static final int MAX_INDENT = 16;

  /** The pretty layout with the default indent and width. */
  public static final FormatOptions PRETTY = new FormatOptions(Layout.PRETTY, 2, 80, Limits.DEFAULT, false);
  /** The compact layout. */
  public static final FormatOptions COMPACT = PRETTY.withLayout(Layout.COMPACT);
  /** The minimised layout. */
  public static final FormatOptions MINIMISED = PRETTY.withLayout(Layout.MINIMISED);

  /**
   * Checks the options.
   *
   * @throws IllegalArgumentException for a negative indent or width, or an indent above {@link
   *     #MAX_INDENT}
   */
  public FormatOptions {
    Objects.requireNonNull(layout, "layout");
    Objects.requireNonNull(limits, "limits");
    if (indent < 0 || indent > MAX_INDENT) {
      throw new IllegalArgumentException("the indent must be 0 to " + MAX_INDENT + ", not " + indent);
    }
    if (width < 0) {
      throw new IllegalArgumentException("the width may not be negative: " + width);
    }
  }

  /** The default options of a layout. */
  public static FormatOptions of(Layout layout) {
    return PRETTY.withLayout(layout);
  }

  public FormatOptions withLayout(Layout value) {
    return new FormatOptions(value, indent, width, limits, stream);
  }

  public FormatOptions withIndent(int value) {
    return new FormatOptions(layout, value, width, limits, stream);
  }

  public FormatOptions withWidth(int value) {
    return new FormatOptions(layout, indent, value, limits, stream);
  }

  /** These options with other limits, of the text read by {@link Haus#format} and of the text written. */
  public FormatOptions withLimits(Limits value) {
    return new FormatOptions(layout, indent, width, value, stream);
  }

  /** The file is a stream ({@code true}): a comma after a single item too. */
  public FormatOptions withStream(boolean value) {
    return new FormatOptions(layout, indent, width, limits, value);
  }
}
