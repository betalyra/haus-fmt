package org.hausfmt;

import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.util.Arrays;
import java.util.Iterator;
import java.util.List;
import java.util.Spliterator;
import java.util.Spliterators;
import java.util.stream.Stream;
import java.util.stream.StreamSupport;

/**
 * Reads the top-level values of a file or stream (spec §6) one at a time from an {@link
 * InputStream}, holding at most one value's text in memory. Errors carry the line and column in
 * the whole input, and have the same codes as when the whole input is parsed at once; but the text
 * limit is that of each value, from the comma before it up to the one after it, so a stream may be
 * of any length.
 *
 * <pre>{@code
 * try (StreamReader reader = new StreamReader(in, StreamOptions.DEFAULT.withStrict(true))) {
 *   for (Value v; (v = reader.read()) != null; ) {
 *     handle(v);
 *   }
 * }
 * }</pre>
 *
 * <p>In strict mode, a stream that ends without a comma after its last value is {@code
 * stream-truncated}. It is also an {@link Iterator}, and {@link #stream()} gives the values as a
 * {@link Stream}; those throw I/O errors as {@link UncheckedIOException}.
 */
public final class StreamReader extends ValueReader<Value> {
  private final StreamOptions options;
  /** Whether the current value is the first of the stream. */
  private boolean first = true;
  /** The position of buf[start] in the whole input. */
  private int line = 1;

  private int column = 1;
  /** The line breaks of the current value before pos, and where its last line starts, from start. */
  private int lineBreaks;

  private int lastLine;

  /** What the scanner is inside of. */
  private Mode mode = Mode.CODE;
  /** The closing brackets that the open ones need, the innermost last. */
  private byte[] closers = new byte[64];

  private int depth;
  /** Nesting of block comments. */
  private int comments;

  /** A reader of the values in {@code in}, with the default options. */
  public StreamReader(InputStream in) {
    this(in, StreamOptions.DEFAULT);
  }

  /** A reader of the values in {@code in}. */
  public StreamReader(InputStream in, StreamOptions options) {
    super(in, options.limits());
    this.options = options;
  }

  /** The values that remain, as a sequential stream. */
  public Stream<Value> stream() {
    return StreamSupport.stream(Spliterators.spliteratorUnknownSize(this, Spliterator.ORDERED | Spliterator.NONNULL), false);
  }

  @Override
  Value readNext() throws IOException {
    while (true) {
      Found found = scan();
      if (found == Found.COMMA) {
        int end = pos + 1;
        Value v = parse(end);
        advance(end);
        if (v != null) {
          return v;
        }
        continue; // only whitespace and comments: impossible before a comma, but harmless
      }
      if (found == Found.EARLY_END) {
        parse(pos + Scan.sequenceLength(buf[pos]));
        throw new IllegalStateException("a value whose text ends early was read without an error");
      }
      if (invalid) {
        throw source(start, len, line, column).error(new SyntaxError(valid, ErrorCode.INVALID_UTF8, "invalid UTF-8"));
      }
      if (!eof) {
        fill();
        continue;
      }
      // The rest of the input, after the last comma.
      if (start == len) {
        return null;
      }
      Value v = parse(len);
      advance(len);
      if (v != null && options.strict()) {
        throw new HausException(ErrorCode.STREAM_TRUNCATED,
            "the stream ends without a comma after its last value, which may be cut off",
            line, column, null, "','", "end of input");
      }
      return v;
    }
  }

  /** At the first character counted: after the previous comma, or the first of the stream, after a byte order mark (spec §7.2). */
  @Override
  HausException tooLong(String reason) {
    int bom = first && Scan.isBom(buf, start, len) ? 1 : 0;
    return new HausException(ErrorCode.TEXT_TOO_LONG, reason, line, column + bom, null, null, null);
  }

  /**
   * Parses one value's text, {@code buf[start..to)}: whitespace and comments, at most one value,
   * and the comma after it, if any. Null if there is no value.
   */
  private Value parse(int to) {
    Source src = source(start, to, line, column);
    try {
      List<Value> values = Parser.ofCheckedChunks(src, lim, first).file();
      // Two values: the scanner found no comma between them, so the parser reported
      // missing-comma already.
      return values.isEmpty() ? null : values.get(0);
    } catch (SyntaxError e) {
      throw src.error(e);
    }
  }

  /** Moves past a value whose text ends at {@code to}, to which it was scanned, keeping the position. */
  private void advance(int to) {
    column = lineBreaks > 0 ? 1 + count(start + lastLine, to) : column + count(start, to);
    line += lineBreaks;
    lineBreaks = 0;
    start = to;
    pos = to;
    first = false;
    chars = 0;
    mode = Mode.CODE;
    depth = 0;
    comments = 0;
  }

  // ── The scan ──

  private enum Mode {
    CODE,
    LINE_COMMENT,
    BLOCK_COMMENT,
    STRING,
    /** After the opening {@code """} of a block string, on its line. */
    BLOCK_OPENING,
    BLOCK_STRING,
    BYTES
  }

  /** What the scanner stopped at. */
  private enum Found {
    /** The comma after the value, at pos. */
    COMMA,
    /** The character at pos, where the scan can't go on: the text of the value up to it has an error (spec §6). */
    EARLY_END,
    /** The end of what is there. */
    NOTHING
  }

  /** The bytes the scanner stops at in each mode: a line break everywhere, to count the lines. */
  private static final boolean[][] STOPS = new boolean[Mode.values().length][];

  static {
    stops(Mode.CODE, ",{}[]()/\"x");
    stops(Mode.LINE_COMMENT, "");
    stops(Mode.BLOCK_COMMENT, "/*");
    stops(Mode.STRING, "\"\\");
    stops(Mode.BLOCK_STRING, "\"\\");
    stops(Mode.BYTES, "\"");
    boolean[] opening = new boolean[256];
    Arrays.fill(opening, true);
    opening[' '] = false;
    opening['\t'] = false;
    STOPS[Mode.BLOCK_OPENING.ordinal()] = opening;
  }

  private static void stops(Mode mode, String bytes) {
    boolean[] out = new boolean[256];
    out['\n'] = true;
    bytes.chars().forEach(c -> out[c] = true);
    STOPS[mode.ordinal()] = out;
  }

  /**
   * How many bytes after b[i], one the scanner stops at in the mode, say what it starts or ends. The
   * scanner waits for those and no more, so that a value is returned once its comma is read, not
   * later. {@code next} is the byte after it, or 0 if that hasn't arrived.
   */
  private static int lookahead(Mode mode, byte c, byte next) {
    return switch (c) {
      case '"' -> mode != Mode.CODE && mode != Mode.BLOCK_STRING ? 0 : next == '"' ? 2 : 1;
      case '\r' -> mode == Mode.BLOCK_OPENING ? 1 : 0;
      case '/', '*', 'x', '\\' -> mode == Mode.BLOCK_OPENING ? 0 : 1;
      default -> 0;
    };
  }

  /**
   * Scans for the end of the value's text, past strings, comments and brackets as the parser takes
   * them (spec §6, "Items"), from pos on, where it leaves pos. It notes the line breaks on the way,
   * and checks the text limit for the characters before the end, or for the text so far.
   */
  private Found scan() {
    byte[] b = buf;
    int end = valid;
    int i = pos;
    if (first && i == start && Scan.isBom(b, i, end)) {
      i += Scan.BOM_BYTES.length; // the byte order mark is not part of the first value
      pos = i;
    }
    boolean[] stops = STOPS[mode.ordinal()];
    Found found = Found.NOTHING;
    if (first) {
      int hash = start + (Scan.isBom(b, start, end) ? Scan.BOM_BYTES.length : 0);
      if (Scan.startsWith(b, hash, end, VERSION_DIRECTIVE)) {
        // A stream of a later version (spec §6, §10): nothing after its `#haus` is looked at.
        i = hash + VERSION_DIRECTIVE.length() - 1;
        found = Found.EARLY_END;
      }
    }
    while (found == Found.NOTHING) {
      while (i < end && !stops[b[i] & 0xFF]) {
        i++;
      }
      if (i >= end) {
        i = end;
        break;
      }
      byte c = b[i];
      byte next = i + 1 < end ? b[i + 1] : 0;
      if (i + 2 >= end && i + lookahead(mode, c, next) >= end && more()) {
        break;
      }
      Mode to = mode;
      switch (mode) {
        case CODE:
          switch (c) {
            case ',':
              if (depth == 0) {
                found = Found.COMMA;
              }
              break;
            case '{':
              open((byte) '}');
              break;
            case '[':
              open((byte) ']');
              break;
            case '(':
              open((byte) ')');
              break;
            case '}':
            case ']':
            case ')':
              if (depth == 0 || closers[depth - 1] != c) {
                found = Found.EARLY_END;
              } else {
                depth--;
              }
              break;
            case '/':
              if (next == '/') {
                to = Mode.LINE_COMMENT;
                i++;
              } else if (next == '*') {
                to = Mode.BLOCK_COMMENT;
                comments = 1;
                i++;
              }
              break;
            case '"':
              if (next == '"' && i + 2 < end && b[i + 2] == '"') {
                to = Mode.BLOCK_OPENING;
                i += 2;
              } else {
                to = Mode.STRING;
              }
              break;
            case 'x':
              // Not the end of a name: a string or comment before it ends in no word character.
              if (next == '"' && !(i > start && Scan.isWordChar(b[i - 1]))) {
                to = Mode.BYTES;
                i++;
              }
              break;
            default:
              break;
          }
          break;
        case LINE_COMMENT:
          to = Mode.CODE;
          break;
        case BLOCK_COMMENT:
          if (c == '/' && next == '*') {
            comments++;
            i++;
          } else if (c == '*' && next == '/') {
            comments--;
            i++;
            if (comments == 0) {
              to = Mode.CODE;
            }
          }
          break;
        case STRING:
          if (c == '\n') {
            found = Found.EARLY_END;
          } else if (c == '"') {
            to = Mode.CODE;
          } else if (next != '\n') {
            i++; // a backslash takes the next character, of which the first byte is enough
          }
          break;
        case BLOCK_OPENING:
          if (c == '\n') {
            to = Mode.BLOCK_STRING;
          } else if (c != '\r' || next != '\n') {
            found = Found.EARLY_END;
          }
          break;
        case BLOCK_STRING:
          if (c == '\\') {
            if (next != '\n') {
              i++;
            }
          } else if (c == '"' && next == '"' && i + 2 < end && b[i + 2] == '"') {
            to = Mode.CODE;
            i += 2;
          }
          break;
        case BYTES:
          if (c == '\n') {
            found = Found.EARLY_END;
          } else {
            to = Mode.CODE;
          }
          break;
      }
      if (found != Found.NOTHING) {
        break;
      }
      if (c == '\n') {
        lineBreaks++;
        lastLine = i + 1 - start;
      }
      i++;
      if (to != mode) {
        mode = to;
        stops = STOPS[mode.ordinal()];
      }
    }
    i = Math.min(i, end);
    if (over(i)) {
      throw tooLong("a top-level value of more than " + lim.maxTextLength() + " characters");
    }
    chars += count(pos, i);
    pos = i;
    return found;
  }

  private static final String VERSION_DIRECTIVE = "#haus";

  private void open(byte closer) {
    if (depth == closers.length) {
      closers = Arrays.copyOf(closers, 2 * depth);
    }
    closers[depth++] = closer;
  }
}
