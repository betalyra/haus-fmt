package org.hausfmt;

import java.io.IOException;
import java.io.UncheckedIOException;
import java.util.Arrays;
import java.util.Base64;
import java.util.Objects;
import java.util.function.Consumer;
import java.util.stream.IntStream;

/**
 * Where a writer puts its text: in memory, or in pieces into a sink (spec §7.1, "Memory of
 * writers"). Writers append to {@link #b}, and call {@link #sync} after each part, which counts the
 * characters against the text limit of formatted text (spec §11, "Sizes") and empties {@code b}
 * into the sink. An error ends the writer: the sink then has at most what the limit allows.
 */
final class Output {
  /** How many UTF-16 units a writer collects before they are counted and passed on. */
  private static final int PIECE = 16 << 10;
  /** The longest text kept in memory: just below what a {@code StringBuilder} of any characters holds. */
  private static final int LONGEST = (1 << 30) - (1 << 20);

  final StringBuilder b;
  /** Null to keep the text in memory. */
  private final Appendable sink;
  /** The most characters of each item of a stream, or of the whole text; -1 for no limit. */
  private final int most;
  /** Whether the text is read back as a stream, each item with the limit to itself. */
  private final boolean stream;
  private int left;
  /** {@code b} is counted up to here. */
  private int counted;
  private int item;

  /** Text without a limit; {@code sink} may be null. */
  Output(Appendable sink) {
    this(sink, -1, false);
  }

  Output(Appendable sink, int most, boolean stream) {
    this(sink, most, stream, 0);
  }

  /** {@code length}: how long the text will be at least, 0 if that isn't known. */
  Output(Appendable sink, int most, boolean stream, int length) {
    this.b = new StringBuilder(Math.max(64, sink == null ? length : Math.min(length, 2 * PIECE)));
    this.sink = sink;
    this.most = most;
    this.stream = stream;
    this.left = most;
  }

  /** What {@code writer} writes without a limit, in memory. */
  static String text(Consumer<Output> writer) {
    Output out = new Output(null);
    writer.accept(out);
    return out.end();
  }

  /** Writes what {@code writer} writes without a limit to {@code sink}, whose error is thrown as it is. */
  static void to(Appendable sink, Consumer<Output> writer) throws IOException {
    passing(sink, s -> {
      Output out = new Output(s);
      writer.accept(out);
      out.end();
    });
  }

  /** Runs {@code writer} on {@code sink}, whose error is thrown as it is. */
  static void passing(Appendable sink, Consumer<Appendable> writer) throws IOException {
    Objects.requireNonNull(sink, "out");
    try {
      writer.accept(sink);
    } catch (UncheckedIOException e) {
      throw e.getCause();
    }
  }

  /** Counts and passes on the text, once there is a piece of it. */
  void sync() {
    if (b.length() - counted >= PIECE) {
      pass();
    }
  }

  /** Counts the text written since the last call, and empties {@code b} into the sink. */
  private void pass() {
    if (most >= 0) {
      int n = b.codePointCount(counted, b.length());
      if (n > left) {
        b.setLength(counted);
        empty();
        throw HausException.at(stream ? "$[" + item + "]" : "$", ErrorCode.TEXT_TOO_LONG,
            "the text written is longer than " + most + " characters, the text limit");
      }
      left -= n;
    }
    counted = b.length();
    if (sink != null) {
      if (counted >= PIECE) {
        empty();
      }
    } else if (counted > LONGEST) {
      throw HausException.at("$", ErrorCode.TEXT_TOO_LONG, "the text written is longer than one string holds: write it to an Appendable");
    }
  }

  private void empty() {
    if (sink == null || b.length() == 0) {
      return;
    }
    try {
      sink.append(b);
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
    b.setLength(0);
    counted = 0;
  }

  /** Writes the comma after an item of a stream, which isn't counted; the next item has the limit to itself (spec §7.2). */
  void comma() {
    if (most < 0 || !stream) {
      b.append(',');
      return;
    }
    pass();
    b.append(',');
    counted = b.length();
    left = most;
    item++;
  }

  /** Passes on the rest, at the end; the text, if it is kept in memory. */
  String end() {
    pass();
    empty();
    return b.toString();
  }

  /** Where the piece of a text that starts at {@code from} ends: at {@code to}, or before, not inside a character. */
  static int pieceEnd(String s, int from, int to) {
    if (to - from <= PIECE) {
      return to;
    }
    int end = from + PIECE;
    return Character.isHighSurrogate(s.charAt(end - 1)) ? end - 1 : end;
  }

  /** Writes {@code s} as it is. */
  void text(String s) {
    if (s.length() <= PIECE) {
      b.append(s);
      sync();
      return;
    }
    for (int i = 0; i < s.length(); ) {
      int end = pieceEnd(s, i, s.length());
      b.append(s, i, end);
      sync();
      i = end;
    }
  }

  /** Writes a string as {@code "…"} with the fewest escapes. */
  void quoted(Value.Text t) {
    if (t.plain()) {
      b.append('"');
      text(t.value());
      b.append('"');
    } else {
      quoted(t.value());
    }
  }

  /** Writes {@code s} as a {@code "…"} string with the fewest escapes. */
  void quoted(String s) {
    if (s.length() <= PIECE) {
      Quoting.appendQuoted(b, s);
      return;
    }
    b.append('"');
    for (int i = 0; i < s.length(); ) {
      int end = pieceEnd(s, i, s.length());
      Quoting.appendEscaped(b, s, i, end);
      sync();
      i = end;
    }
    b.append('"');
  }

  /** Writes a key: bare when it can be, quoted otherwise. */
  void key(String key) {
    if (Scan.isIdent(key)) {
      text(key);
    } else {
      quoted(key);
    }
  }

  /** Writes a byte string, {@code x"…"}, in lowercase hex. */
  void bytes(Value.Bytes v) {
    b.append("x\"");
    hex(v.unsafeBytes());
    b.append('"');
  }

  /** Writes bytes as lowercase hex, two digits per byte. */
  void hex(byte[] bytes) {
    for (int i = 0; i < bytes.length; i += PIECE) {
      WriteCheck.appendHex(b, bytes, i, Math.min(bytes.length - i, PIECE) + i);
      sync();
    }
  }

  /** Writes bytes in base64 with padding (RFC 4648 §4). */
  void base64(byte[] bytes) {
    int piece = PIECE - PIECE % 3; // whole groups of three bytes, which need no padding
    for (int i = 0; i < bytes.length; i += piece) {
      byte[] part = bytes.length <= piece ? bytes : Arrays.copyOfRange(bytes, i, Math.min(bytes.length - i, piece) + i);
      b.append(Base64.getEncoder().encodeToString(part));
      sync();
    }
  }

  /** Writes a number, byte string or {@code "…"} string as written in the source. */
  void spelling(String text) {
    if (!Quoting.hasSeparators(text)) {
      text(text);
      return;
    }
    for (int i = 0; i < text.length(); ) {
      int end = pieceEnd(text, i, text.length());
      Quoting.appendSpelling(b, text, i, end);
      sync();
      i = end;
    }
  }

  /** 0 to 64 spaces. */
  private static final String[] SPACES = IntStream.rangeClosed(0, 64).mapToObj(" "::repeat).toArray(String[]::new);

  void spaces(int n) {
    int most = SPACES.length - 1;
    int left = n;
    for (; left > most; left -= most) {
      b.append(SPACES[most]);
    }
    b.append(SPACES[left]);
  }

  /** Writes a string with line feeds as a {@code """} block string, its lines indented by {@code indent} (spec §11). */
  void blockString(String s, int indent) {
    b.append("\"\"\"\n");
    for (int from = 0; from >= 0; ) {
      int feed = s.indexOf('\n', from);
      int end = feed < 0 ? s.length() : feed;
      if (from < end) {
        spaces(indent);
      }
      for (int i = from; i < end; ) {
        int to = pieceEnd(s, i, end);
        Quoting.appendBlockLine(b, s, i, to, end);
        sync();
        i = to;
      }
      b.append('\n');
      sync();
      from = feed < 0 ? -1 : feed + 1;
    }
    spaces(indent);
    b.append("\"\"\"");
  }
}
