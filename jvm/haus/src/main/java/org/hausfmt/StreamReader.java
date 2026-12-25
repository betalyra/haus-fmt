package org.hausfmt;

import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.util.Arrays;
import java.util.Iterator;
import java.util.List;
import java.util.NoSuchElementException;
import java.util.Spliterator;
import java.util.Spliterators;
import java.util.stream.Stream;
import java.util.stream.StreamSupport;

/**
 * Reads the top-level values of a file or stream (spec §6) one at a time from an {@link
 * InputStream}, holding at most one value's text in memory. Errors carry the line and column in
 * the whole input, and have the same codes as when the whole input is parsed at once.
 *
 * <pre>{@code
 * try (StreamReader reader = new StreamReader(in, StreamOptions.DEFAULT.withStrict(true))) {
 *   for (Value v; (v = reader.read()) != null; ) {
 *     handle(v);
 *   }
 * }
 * }</pre>
 *
 * <p>It is also an {@link Iterator}, and {@link #stream()} gives the values as a {@link Stream};
 * those throw I/O errors as {@link UncheckedIOException}. After an error, every call throws it
 * again.
 */
public final class StreamReader implements Iterator<Value>, Closeable {
  private static final int READ_SIZE = 64 << 10;
  /** The largest array a VM gives. */
  private static final int MAX_BUFFER = Integer.MAX_VALUE - 8;

  private final InputStream in;
  private final StreamOptions options;
  private RuntimeException error;
  private IOException ioError;
  private Value peeked;

  private byte[] buf = new byte[READ_SIZE];
  private int len;
  /**
   * How far buf is checked: buf[start..valid) is valid UTF-8, and after it come at most three bytes
   * of a character that hasn't arrived whole, or, once {@link #invalid}, a byte that isn't UTF-8.
   */
  private int valid;
  /** Whether buf[valid] is no UTF-8: the values before it are read first, and nothing after it. */
  private boolean invalid;
  /** The start of the current value's text in buf. */
  private int start;
  /** How far the scanner has read. */
  private int pos;
  /** Whether the input has no more bytes. */
  private boolean eof;
  /** Whether the current value is the first of the stream. */
  private boolean first = true;
  /** Characters of the current value before pos. */
  private int chars;
  /** Whether buf[start..valid) is ASCII, where a character is a byte. */
  private boolean ascii;
  /** The position of buf[start] in the whole input. */
  private int line = 1;

  private int column = 1;
  /** The line breaks of the current value before pos, and where its last line starts, from start. */
  private int lineBreaks;

  private int lastLine;
  private final ScanState scan = new ScanState();

  /** A reader of the values in {@code in}, with the default options. */
  public StreamReader(InputStream in) {
    this(in, StreamOptions.DEFAULT);
  }

  /** A reader of the values in {@code in}. */
  public StreamReader(InputStream in, StreamOptions options) {
    this.in = in;
    this.options = options;
  }

  /**
   * The next value, or null when there are no more.
   *
   * @throws HausException for invalid input, a value longer than {@link Limits#maxValueLength()},
   *     or, in strict mode, a stream that ends without a comma ({@code stream-truncated})
   * @throws IOException if the input can't be read
   */
  public Value read() throws IOException {
    if (peeked != null) {
      Value v = peeked;
      peeked = null;
      return v;
    }
    if (error != null) {
      throw error;
    }
    if (ioError != null) {
      throw ioError;
    }
    try {
      return next0();
    } catch (HausException e) {
      error = e;
      throw e;
    } catch (IOException e) {
      ioError = e;
      throw e;
    }
  }

  @Override
  public boolean hasNext() {
    if (peeked == null) {
      try {
        peeked = read();
      } catch (IOException e) {
        throw new UncheckedIOException(e);
      }
    }
    return peeked != null;
  }

  @Override
  public Value next() {
    if (!hasNext()) {
      throw new NoSuchElementException();
    }
    Value v = peeked;
    peeked = null;
    return v;
  }

  /** The values that remain, as a sequential stream. */
  public Stream<Value> stream() {
    return StreamSupport.stream(Spliterators.spliteratorUnknownSize(this, Spliterator.ORDERED | Spliterator.NONNULL), false);
  }

  /** Closes the input. */
  @Override
  public void close() throws IOException {
    in.close();
  }

  private Value next0() throws IOException {
    while (true) {
      int comma = findComma();
      if (comma >= 0) {
        Value v = parse(comma + 1);
        advance(comma + 1);
        if (v != null) {
          return v;
        }
        continue; // only whitespace and comments: impossible before a comma, but harmless
      }
      if (invalid) {
        throw new Source(buf, start, len, line, column)
            .error(new SyntaxError(valid, ErrorCode.INVALID_UTF8, "invalid UTF-8"));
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
      if (v == null) {
        return null;
      }
      if (options.strict()) {
        throw new HausException(ErrorCode.STREAM_TRUNCATED,
            "the stream ends without a comma after its last value, which may be cut off",
            line, column, null, "','", "end of input");
      }
      return v;
    }
  }

  /**
   * Reads more input, keeping the current value, and checks it for UTF-8 (spec §4): bytes that
   * aren't are no characters, so the value limit doesn't count them and wouldn't bound them.
   */
  private void fill() throws IOException {
    if (start > 0 && start >= len / 2) {
      System.arraycopy(buf, start, buf, 0, len - start);
      len -= start;
      pos -= start;
      valid -= start;
      start = 0;
    }
    if (buf.length - len < READ_SIZE && buf.length < MAX_BUFFER) {
      buf = Arrays.copyOf(buf, (int) Math.min(2L * buf.length + READ_SIZE, MAX_BUFFER));
    }
    if (len == buf.length) {
      // Only with a larger value limit than the default, whose longest value has 256 MiB.
      throw tooLong("a top-level value of more than " + len + " bytes");
    }
    int n = in.read(buf, len, buf.length - len);
    if (n < 0) {
      eof = true;
    } else {
      len += n;
    }
    int plain = Scan.asciiEnd(buf, valid, len);
    ascii = plain == len && (ascii || start == valid);
    valid = Scan.invalidUtf8(buf, plain, len);
    invalid = valid < len && (eof || !Scan.isCutSequence(buf, valid, len));
  }

  /**
   * {@code value-too-long}, at the first character counted: after the previous comma, or the first
   * of the stream, after a byte order mark (spec §7).
   */
  private HausException tooLong(String reason) {
    int bom = first && start == 0 && Scan.isBom(buf, 0, len) ? 1 : 0;
    return new HausException(ErrorCode.VALUE_TOO_LONG, reason, line, column + bom, null, null, null);
  }

  /**
   * Parses one value's text, {@code buf[start..to)}: whitespace and comments, at most one value,
   * and the comma after it, if any. Null if there is no value.
   */
  private Value parse(int to) {
    Source src = new Source(buf, start, to, line, column);
    try {
      List<Value> values = Parser.ofCheckedChunks(src, options.limits(), first).file();
      // Two values: the scanner found no comma between them, so the parser reported
      // missing-comma already.
      return values.isEmpty() ? null : values.get(0);
    } catch (SyntaxError e) {
      throw src.error(e);
    }
  }

  /** The characters of buf[from..to), part of the current value. */
  private int count(int from, int to) {
    return ascii ? to - from : Scan.countChars(buf, from, to);
  }

  /** Moves past a value whose text ends at {@code to}, to which it was scanned, keeping the position. */
  private void advance(int to) {
    column = lineBreaks > 0 ? 1 + count(start + lastLine, to) : column + count(start, to);
    line += lineBreaks;
    lineBreaks = 0;
    start = to;
    pos = Math.max(pos, to);
    first = false;
    chars = 0;
    scan.reset();
  }

  /** What the scanner is inside of. */
  private enum Mode {
    CODE,
    LINE_COMMENT,
    BLOCK_COMMENT,
    STRING,
    BLOCK_STRING,
    BYTES
  }

  /**
   * The state of the scanner that finds the top-level commas. It only needs to know where strings,
   * comments and brackets are; the parser checks everything else. On valid input it agrees with
   * the parser, and on invalid input it never ends a construct before the parser would, so the text
   * it hands the parser holds the first error.
   */
  private static final class ScanState {
    Mode mode = Mode.CODE;
    /** Open brackets. */
    int depth;
    /** Nesting of block comments. */
    int comments;

    void reset() {
      mode = Mode.CODE;
      depth = 0;
      comments = 0;
    }
  }

  /** What the scanner stops at in each mode, by byte: a line break everywhere, to count the lines. */
  private static final boolean[] CODE_STOPS = stops(",{}[]()/\"x");

  private static final boolean[] LINE_COMMENT_STOPS = stops("");
  private static final boolean[] BLOCK_COMMENT_STOPS = stops("/*");
  private static final boolean[] STRING_STOPS = stops("\"\\");
  private static final boolean[] BYTES_STOPS = stops("\"");

  private static boolean[] stops(String bytes) {
    boolean[] out = new boolean[256];
    out['\n'] = true;
    bytes.chars().forEach(c -> out[c] = true);
    return out;
  }

  private static boolean[] stops(Mode mode) {
    return switch (mode) {
      case CODE -> CODE_STOPS;
      case LINE_COMMENT -> LINE_COMMENT_STOPS;
      case BLOCK_COMMENT -> BLOCK_COMMENT_STOPS;
      case STRING, BLOCK_STRING -> STRING_STOPS;
      case BYTES -> BYTES_STOPS;
    };
  }

  /**
   * How many bytes after c, one the scanner stops at in the mode, say what c starts or ends. The
   * scanner waits for those and no more, so that a value is returned once its comma is read, not
   * later.
   */
  private static int lookahead(Mode mode, byte c) {
    return switch (c) {
      case '"' -> mode == Mode.CODE || mode == Mode.BLOCK_STRING ? 2 : 0;
      case '/', '*', 'x', '\\' -> 1;
      default -> 0;
    };
  }

  /**
   * Scans for the next top-level comma: its offset in buf, or −1 if more input is needed (or there
   * is none). It notes the line breaks on the way, and checks the value limit (spec §7) at the
   * comma, or for the text so far.
   */
  private int findComma() {
    byte[] b = buf;
    int end = valid;
    boolean more = !eof && !invalid;
    int i = pos;
    if (first && start == 0 && i == 0 && Scan.isBom(b, 0, end)) {
      i = Scan.BOM_BYTES.length; // the byte order mark is not part of the first value
      pos = i;
    }
    Mode mode = scan.mode;
    int depth = scan.depth;
    int comments = scan.comments;
    boolean[] stops = stops(mode);
    while (true) {
      while (i < end && !stops[b[i] & 0xFF]) {
        i++;
      }
      if (i >= end) {
        i = end;
        break;
      }
      byte c = b[i];
      if (more && i + 2 >= end && i + lookahead(mode, c) >= end) {
        break;
      }
      byte next = i + 1 < end ? b[i + 1] : 0;
      Mode to = mode;
      switch (mode) {
        case CODE:
          switch (c) {
            case ',':
              if (depth == 0) {
                checkLength(i);
                pos = i;
                return i;
              }
              break;
            case '{':
            case '[':
            case '(':
              depth++;
              break;
            case '}':
            case ']':
            case ')':
              depth = Math.max(depth - 1, 0);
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
                to = Mode.BLOCK_STRING;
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
          if (c != '\\') {
            to = Mode.CODE;
          } else if (next == '"' || next == '\\') {
            i++;
          }
          break;
        case BLOCK_STRING:
          if (c == '\\') {
            if (next == '"' || next == '\\') {
              i++;
            }
          } else if (c == '"' && next == '"' && i + 2 < end && b[i + 2] == '"' && afterBlanks(i)) {
            to = Mode.CODE;
            i += 2;
          }
          break;
        case BYTES:
          to = Mode.CODE;
          break;
      }
      if (c == '\n') {
        lineBreaks++;
        lastLine = i + 1 - start;
      }
      i++;
      if (to != mode) {
        mode = to;
        stops = stops(mode);
      }
    }
    checkLength(i);
    chars += count(pos, i);
    pos = i;
    scan.mode = mode;
    scan.depth = depth;
    scan.comments = comments;
    return -1;
  }

  /** Whether only spaces and tabs stand between the last line break and buf[i], in a block string. */
  private boolean afterBlanks(int i) {
    int j = i - 1;
    while (buf[j] == ' ' || buf[j] == '\t') {
      j--; // ends at the latest at the opening quotes
    }
    return buf[j] == '\n';
  }

  /** Checks the value's characters up to {@code to}, before the comma, against the value limit. */
  private void checkLength(int to) {
    int limit = options.limits().maxValueLength();
    if (to - start > limit && chars + count(pos, to) > limit) {
      throw tooLong("a top-level value of more than " + limit + " characters");
    }
  }
}
