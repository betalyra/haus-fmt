package org.hausfmt;

/**
 * An error reported by haus. Every error has a {@link ErrorCode} from the catalogue (spec §17).
 * An error in text has a 1-based {@link #line()} and {@link #column()}, counted in code points
 * (spec §8); both are 0 for an error without a place in text. An error in a value has a {@link
 * #path()}, such as {@code $.items[2]}.
 *
 * <p>{@link #getMessage()} is {@code line:column: path: reason [code]}, leaving out what the error
 * doesn't have; {@link #reason()} is the message for people alone, and {@link #toJson()} the JSON
 * form of spec §17.
 */
public final class HausException extends RuntimeException {
  private static final long serialVersionUID = 1L;

  private final ErrorCode code;
  private final String reason;
  private final int line;
  private final int column;
  private final String path;
  private final String expected;
  private final String found;
  private final String type;

  HausException(
      ErrorCode code, String reason, int line, int column, String path, String expected, String found) {
    this(code, reason, line, column, path, expected, found, null, null);
  }

  private HausException(
      ErrorCode code,
      String reason,
      int line,
      int column,
      String path,
      String expected,
      String found,
      String type,
      Throwable cause) {
    super(null, cause, false, false);
    this.code = code;
    this.reason = reason;
    this.line = line;
    this.column = column;
    this.path = path;
    this.expected = expected;
    this.found = found;
    this.type = type;
  }

  /**
   * An error without a place, with a code from the catalogue: for codecs ({@link Codec}) that
   * reject a value or a host value with a code of their own, such as {@code cannot-encode}.
   */
  public static HausException of(ErrorCode code, String reason) {
    return new HausException(code, reason, 0, 0, null, null, null);
  }

  /**
   * A rule's rejection, {@code rule-rejected} (spec/rules.md §9.5): the rule of the type {@code
   * type} (its id, {@code @haus-fmt/money@1#Currency}) rejects the value, for {@code reason}, the
   * failing condition's message. Only the decoder makes it, at the value.
   */
  static HausException ruleRejected(String type, String reason) {
    return new HausException(ErrorCode.RULE_REJECTED, reason, 0, 0, null, null, null, type, null);
  }

  /** An error at a place in a value. */
  static HausException at(String path, ErrorCode code, String reason) {
    return new HausException(code, reason, 0, 0, path, null, null);
  }

  /**
   * An application's codec's rejection, {@code codec-rejected} (spec §13.4), at {@code path}: the
   * codec of the type {@code type} failed with {@code cause}.
   */
  static HausException codecRejected(String path, String type, Throwable cause, String reason) {
    return new HausException(ErrorCode.CODEC_REJECTED, reason, 0, 0, path, null, null, type, cause);
  }

  /** The error at another place in a value. */
  HausException withPath(String newPath) {
    return new HausException(
        code, reason, line, column, newPath, expected, found, type, getCause());
  }

  /** The error with another message for people. */
  HausException withReason(String newReason) {
    return new HausException(
        code, newReason, line, column, path, expected, found, type, getCause());
  }

  /** The error at another place in text. */
  HausException withPosition(int newLine, int newColumn) {
    return new HausException(
        code, reason, newLine, newColumn, path, expected, found, type, getCause());
  }

  /** The code of the mistake (spec §17). */
  public ErrorCode code() {
    return code;
  }

  /** What went wrong, for people, without the position. */
  public String reason() {
    return reason;
  }

  /** The 1-based line of an error in text, or 0. */
  public int line() {
    return line;
  }

  /** The 1-based column of an error in text, in code points, or 0. */
  public int column() {
    return column;
  }

  /** The place in a value, such as {@code $.items[2]}, or null. Its keys are whole; the message cuts long ones. */
  public String path() {
    return path;
  }

  /** What should be there, where that is natural, or null. */
  public String expected() {
    return expected;
  }

  /** What is there instead, where that is natural, or null. */
  public String found() {
    return found;
  }

  /**
   * The id of the type whose codec or rule rejected the value, such as {@code @haus-fmt/money@1#Currency},
   * in {@code codec-rejected} and {@code rule-rejected}; else null. In {@code codec-rejected},
   * {@link #getCause()} is what the application's codec failed with (spec §13.4); it is no member
   * of {@link #toJson()}.
   */
  public String type() {
    return type;
  }

  /** A concrete fix: the catalogue's fix for the code. */
  public String hint() {
    return code.hint();
  }

  @Override
  public String getMessage() {
    StringBuilder b = new StringBuilder();
    if (line > 0) {
      b.append(line).append(':').append(column).append(": ");
    }
    if (path != null) {
      b.append(Path.shown(path)).append(": ");
    }
    return b.append(reason).append(" [").append(code.code()).append(']').toString();
  }

  /**
   * The error as JSON (spec §17): code, message, line, column, path, expected, found, type, hint
   * and docs, leaving out members that don't apply.
   */
  public String toJson() {
    Output out = new Output(null);
    member(out, "code", code.code());
    member(out, "message", reason);
    if (line > 0) {
      out.b.append(",\"line\":").append(line).append(",\"column\":").append(column);
    }
    member(out, "path", path);
    member(out, "expected", expected);
    member(out, "found", found);
    member(out, "type", type);
    member(out, "hint", hint());
    member(out, "docs", code.docs());
    out.b.append('}');
    return out.end();
  }

  private static void member(Output out, String name, String value) {
    if (value == null) {
      return;
    }
    out.b.append(out.b.length() == 0 ? '{' : ',');
    JsonWriter.string(out, name);
    out.b.append(':');
    JsonWriter.string(out, value);
  }
}
