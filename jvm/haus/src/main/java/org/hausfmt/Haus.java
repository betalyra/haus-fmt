package org.hausfmt;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.util.Collections;
import java.util.Iterator;
import java.util.List;
import java.util.Objects;

/**
 * Reading and writing haus text (spec §1–§12).
 *
 * <pre>{@code
 * Value order = Haus.parse("{ id: 7, total: Money(44.40, EUR) }");
 * Value.Record r = (Value.Record) order;
 * String text = Haus.write(order, FormatOptions.COMPACT);   // { id: 7, total: Money(44.40, EUR) }
 * String hash = Haus.hash(order);                           // SHA-256 of the canonical form
 * }</pre>
 *
 * <p>Text is UTF-8: a {@code byte[]} is read as it is (invalid UTF-8 is an error), a {@code String}
 * as its UTF-8 bytes. A leading byte order mark is skipped. Every error is a {@link HausException}
 * with a code from the catalogue (spec §17).
 */
public final class Haus {
  private Haus() {}

  // ── Parsing ──

  /**
   * Reads text that must hold exactly one value (spec §6), with the default limits.
   *
   * @throws HausException for invalid text, or none or several values ({@code not-one-value})
   */
  public static Value parse(String text) {
    return parse(text, Limits.DEFAULT);
  }

  /** {@link #parse(String)} with the given limits. */
  public static Value parse(String text, Limits limits) {
    return parse(Source.of(text, limits), limits);
  }

  /** {@link #parse(String)} of UTF-8 bytes. */
  public static Value parse(byte[] text) {
    return parse(text, Limits.DEFAULT);
  }

  /** {@link #parse(String)} of UTF-8 bytes, with the given limits. */
  public static Value parse(byte[] text, Limits limits) {
    return parse(Source.of(text, limits), limits);
  }

  /** A single document: {@code not-one-value} at the end of the input (spec §8) unless one value. */
  private static Value parse(Source src, Limits limits) {
    List<Value> values = parseAll(src, limits);
    if (values.size() != 1) {
      throw src.error(new SyntaxError(Integer.MAX_VALUE, ErrorCode.NOT_ONE_VALUE,
          "expected exactly one value, found " + values.size(), "one value", values.size() + " values"));
    }
    return values.get(0);
  }

  /**
   * Reads a file (spec §1, §6): zero or more top-level values, separated by commas, with an
   * optional comma after the last, with the default limits. The text limit is that of the whole
   * text: read a long file of many values with a {@link StreamReader}.
   */
  public static List<Value> parseAll(String text) {
    return parseAll(text, Limits.DEFAULT);
  }

  /** {@link #parseAll(String)} with the given limits. */
  public static List<Value> parseAll(String text, Limits limits) {
    return parseAll(Source.of(text, limits), limits);
  }

  /** {@link #parseAll(String)} of UTF-8 bytes. */
  public static List<Value> parseAll(byte[] text) {
    return parseAll(text, Limits.DEFAULT);
  }

  /** {@link #parseAll(String)} of UTF-8 bytes, with the given limits. */
  public static List<Value> parseAll(byte[] text, Limits limits) {
    return parseAll(Source.of(text, limits), limits);
  }

  private static List<Value> parseAll(Source src, Limits limits) {
    Objects.requireNonNull(limits, "limits");
    try {
      return Collections.unmodifiableList(new Parser(src, limits, false, true).file());
    } catch (SyntaxError e) {
      throw src.error(e);
    }
  }

  /**
   * The one value of a single document (spec §6), or {@code not-one-value}; {@code path} is the
   * error's path: {@code $} when the value is read with a type, none for untyped text.
   */
  static Value one(List<Value> values, String path) {
    if (values.size() != 1) {
      throw new HausException(ErrorCode.NOT_ONE_VALUE, "expected exactly one value, found " + values.size(),
          0, 0, path, "one value", values.size() + " values");
    }
    return values.get(0);
  }

  // ── Formatting ──

  /**
   * Reformats haus text in a standard layout (spec §11). Numbers, byte strings and {@code "…"}
   * strings keep their spelling. The pretty layout keeps comments and blank lines; compact and
   * minimised drop them (see {@link #hasComments}).
   *
   * @throws HausException for invalid text, and {@code text-too-long} when the text read or the
   *     result is over the text limit: that of each item when the options say that the file is a
   *     stream, then at {@code $[i]}
   */
  public static String format(String text, FormatOptions options) {
    return Printer.print(syntax(text, options), options, null);
  }

  /** {@link #format(String, FormatOptions)} of UTF-8 bytes. */
  public static String format(byte[] text, FormatOptions options) {
    return Printer.print(syntax(text, options), options, null);
  }

  private static Syntax.File syntax(String text, FormatOptions options) {
    return options.stream() ? syntax(Source.utf8(text), options) : syntax(Source.of(text, options.limits()), options.limits());
  }

  private static Syntax.File syntax(byte[] text, FormatOptions options) {
    Limits limits = options.limits();
    if (!options.stream()) {
      return syntax(Source.of(text, limits), limits);
    }
    if (text.length > limits.maxTextLength()) {
      // The limit is that of each item: reading them checks it.
      new StreamReader(new ByteArrayInputStream(text), StreamOptions.DEFAULT.withLimits(limits)).forEachRemaining(v -> { });
    }
    return syntax(new Source(text), limits);
  }

  /**
   * {@link #format(String, FormatOptions)}, written to {@code out} in pieces. When the result is
   * {@code text-too-long}, {@code out} has at most what the limit allows of it.
   *
   * @throws IOException if {@code out} can't be written to
   */
  public static void format(String text, FormatOptions options, Appendable out) throws IOException {
    Output.passing(out, sink -> Printer.print(syntax(text, options), options, sink));
  }

  /** {@link #format(String, FormatOptions, Appendable)} of UTF-8 bytes. */
  public static void format(byte[] text, FormatOptions options, Appendable out) throws IOException {
    Output.passing(out, sink -> Printer.print(syntax(text, options), options, sink));
  }

  /**
   * Whether haus text has comments, which the compact and minimised layouts drop (spec §11: a
   * tool that rewrites a file in place in those layouts refuses when it has comments, unless asked
   * to drop them).
   */
  public static boolean hasComments(String text) {
    return syntax(Source.of(text, Limits.DEFAULT), Limits.DEFAULT).hasComments();
  }

  /** {@link #hasComments(String)} of UTF-8 bytes. */
  public static boolean hasComments(byte[] text) {
    return syntax(Source.of(text, Limits.DEFAULT), Limits.DEFAULT).hasComments();
  }

  /** The syntax tree of a text, with its comments. */
  static Syntax.File syntax(Source src, Limits limits) {
    try {
      Parser p = new Parser(src, limits, true, true);
      p.file();
      return p.syntax();
    } catch (SyntaxError e) {
      throw src.error(e);
    }
  }

  // ── Writing values ──

  /** Writes a value in the pretty layout, as a file holding it alone. See {@link #write(Value, FormatOptions)}. */
  public static String write(Value value) {
    return write(value, FormatOptions.PRETTY);
  }

  /**
   * Writes a value in a layout, as a file holding it alone. Without source text, numbers are
   * written normalized and in decimal, byte strings in lowercase hex without spaces, and strings
   * with the fewest escapes. The text ends with a line break.
   *
   * <p>Every value can be written (spec §11): it is within the limits it was built with. Only the
   * pretty layout has a limit, as its indentation can make the text many times longer.
   *
   * @throws HausException {@code text-too-long} for a pretty text over the options' text limit
   */
  public static String write(Value value, FormatOptions options) {
    return write(List.of(value).iterator(), options.withStream(false), null, ValueBuilder.knownLength(value));
  }

  /** {@link #write(Value, FormatOptions)}, written to {@code out} as {@link #writeAll(Iterable, FormatOptions, Appendable)} writes. */
  public static void write(Value value, FormatOptions options, Appendable out) throws IOException {
    Output.passing(out, sink -> write(List.of(value).iterator(), options.withStream(false), sink));
  }

  /**
   * Writes values as a file (spec §6): one value alone, two or more as a stream with a comma after
   * each; with {@link FormatOptions#stream()}, a single value has a comma after it too. See {@link
   * #write(Value, FormatOptions)}; with {@code stream}, the text limit of the pretty layout is that
   * of each value, and its error at the value's index, {@code $[3]}.
   */
  public static String writeAll(Iterable<? extends Value> values, FormatOptions options) {
    return write(values.iterator(), options, null);
  }

  /**
   * {@link #writeAll(Iterable, FormatOptions)}, written to {@code out} in pieces: a {@code
   * Writer}, for an {@code OutputStream} a {@code OutputStreamWriter} in UTF-8, which the caller
   * flushes. It holds no more than a value and a piece of text at a time. When a value is {@code
   * text-too-long}, {@code out} has the values before it, and at most what the limit allows of it.
   *
   * @throws IOException if {@code out} can't be written to
   */
  public static void writeAll(Iterable<? extends Value> values, FormatOptions options, Appendable out) throws IOException {
    Output.passing(out, sink -> write(values.iterator(), options, sink));
  }

  /** Writes values as a file to {@code sink}, or returns the text if that is null. */
  private static String write(Iterator<? extends Value> values, FormatOptions options, Appendable sink) {
    return write(values, options, sink, 0);
  }

  /** {@code length}: how many characters it will write at least, 0 if that isn't known. */
  private static String write(Iterator<? extends Value> values, FormatOptions options, Appendable sink, int length) {
    if (options.layout() != Layout.PRETTY) {
      Output out = new Output(sink, -1, false, length);
      new LineWriter(out, options.layout() == Layout.MINIMISED).file(values, options.stream());
      return out.end();
    }
    Output out = new Output(sink, options.limits().maxTextLength(), options.stream(), length);
    new PrettyWriter(out, options.indent(), options.width()).file(values, options.stream());
    return out.end();
  }

  /**
   * Checks that a value is within the limits (spec §7, §9.8), for a value built with others: its
   * numbers, its nesting (a record payload counting one level, an empty container one level), and
   * its length written out ({@code text-too-long}, at {@code $}).
   *
   * @throws HausException with the path of the problem, such as {@code $.items[2]}
   */
  public static void check(Value value, Limits limits) {
    ValueCheck.check(value, limits);
  }

  // ── Canonical form and hashing ──

  /**
   * The canonical form of a value (spec §12): one exact text, so that two values are equal
   * exactly when their canonical forms are identical. Records are sorted by key, numbers
   * normalized and in decimal, and there is no whitespace outside strings.
   *
   * <p>It is total (spec §12): every value has one, and no limit applies.
   */
  public static String canonical(Value value) {
    return Output.text(out -> Canonical.write(out, value));
  }

  /**
   * {@link #canonical(Value)}, written to {@code out} in pieces.
   *
   * @throws IOException if {@code out} can't be written to
   */
  public static void canonical(Value value, Appendable out) throws IOException {
    Output.to(out, o -> Canonical.write(o, value));
  }

  /**
   * The SHA-256 digest of the canonical form of a value, as 64 lowercase hex digits (spec §12),
   * total as {@link #canonical} is. The hash is unkeyed: don't publish the hash of a document with
   * private content (spec §9).
   */
  public static String hash(Value value) {
    return Canonical.hash(List.of(value));
  }

  /**
   * The hash of a list of values, such as a whole file (spec §12): the SHA-256 digest of their
   * canonical forms joined by {@code ,}. A list of one value hashes like the value, and the empty
   * list to the digest of the empty text. The items of a stream are hashed one by one with {@link
   * #hash}. Total, as {@link #canonical} is.
   */
  public static String hashAll(List<Value> values) {
    return Canonical.hash(values);
  }

  /**
   * Orders values by the UTF-8 bytes of their canonical forms, shorter first when one is a prefix
   * of the other (spec §12): a total order consistent with equality, for sorting. It is not
   * numeric order: {@code 10} sorts before {@code 9}. Total, as {@link #canonical} is.
   */
  public static int compare(Value a, Value b) {
    return Canonical.compare(a, b);
  }
}
