package org.hausfmt;

import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.util.Arrays;
import java.util.Iterator;
import java.util.NoSuchElementException;

/**
 * Reads values one at a time from an {@link InputStream}: haus text ({@link StreamReader}) or JSON
 * Lines ({@link JsonLinesReader}). It holds the text of at most one value, which the text limit
 * bounds ({@link Limits#maxTextLength}), and what the input gave at once; not the values it has
 * returned. It returns a value as soon as the comma or the line feed after it is read, and gives
 * the values and the first error in their order, however the input is cut into pieces. A reader
 * belongs to one stream, and to one thread at a time.
 *
 * <p>It is an {@link Iterator}, which throws the input's errors as {@link UncheckedIOException}.
 * After an error, every call throws it again.
 *
 * @param <T> what it gives: {@link Value}, or {@link Decoded} for values read with a schema type
 */
public abstract sealed class ValueReader<T> implements Iterator<T>, Closeable permits StreamReader, JsonLinesReader {
  private static final int READ_SIZE = 64 << 10;
  /** The largest array a VM gives. */
  private static final int MAX_BUFFER = Integer.MAX_VALUE - 8;

  private final InputStream in;
  final Limits lim;
  private RuntimeException error;
  private IOException ioError;
  private T peeked;

  byte[] buf = new byte[READ_SIZE];
  int len;
  /**
   * How far buf is checked: buf[start..valid) is valid UTF-8, and after it come at most three bytes
   * of a character that hasn't arrived whole, or, once {@link #invalid}, a byte that isn't UTF-8.
   */
  int valid;
  /** Whether buf[valid] is no UTF-8: the values before it are read first, and nothing after it. */
  boolean invalid;
  /** The start of the current value's text in buf. */
  int start;
  /** How far the reader has looked for the end of the value. */
  int pos;
  /** Characters of the current value before pos. */
  int chars;
  /** Whether the input has no more bytes. */
  boolean eof;
  /** Whether buf[start..valid) is ASCII, where a character is a byte. */
  private boolean ascii;

  ValueReader(InputStream in, Limits lim) {
    this.in = in;
    this.lim = lim;
  }

  /**
   * The next value, or null when there are no more.
   *
   * @throws HausException for invalid input, or a value longer than {@link Limits#maxTextLength()}
   * @throws IOException if the input can't be read
   */
  public final T read() throws IOException {
    if (peeked != null) {
      T v = peeked;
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
      return readNext();
    } catch (HausException e) {
      error = e;
      throw e;
    } catch (IOException e) {
      ioError = e;
      throw e;
    }
  }

  @Override
  public final boolean hasNext() {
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
  public final T next() {
    if (!hasNext()) {
      throw new NoSuchElementException();
    }
    T v = peeked;
    peeked = null;
    return v;
  }

  /** Closes the input. */
  @Override
  public final void close() throws IOException {
    in.close();
  }

  abstract T readNext() throws IOException;

  /** {@code text-too-long} at the first character of the current value. */
  abstract HausException tooLong(String reason);

  /**
   * Reads more input, keeping the current value, and checks it for UTF-8 (spec §4): bytes that
   * aren't are no characters, so the text limit doesn't count them and wouldn't bound them.
   */
  final void fill() throws IOException {
    if (start > 0 && (start >= len / 2 || buf.length - len < READ_SIZE)) {
      System.arraycopy(buf, start, buf, 0, len - start);
      len -= start;
      pos -= start;
      valid -= start;
      start = 0;
    }
    if (buf.length - len < READ_SIZE) {
      // Never more than the limit's characters take, at four bytes each, and a piece (spec §7.1).
      long most = Math.min(MAX_BUFFER, 4L * lim.maxTextLength() + 2 * READ_SIZE);
      buf = Arrays.copyOf(buf, (int) Math.min(most, 2L * buf.length));
    }
    if (len == buf.length) {
      throw tooLong("a value of more than " + len + " bytes");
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

  /** The characters of buf[from..to), part of the current value. */
  final int count(int from, int to) {
    return ascii ? to - from : Scan.countChars(buf, from, to);
  }

  /** Whether the text of the current value up to {@code to}, not before pos, is over the text limit. */
  final boolean over(int to) {
    int limit = lim.maxTextLength();
    return to - start > limit && chars + count(pos, to) > limit;
  }

  /** Whether the next byte may still arrive: neither the end of the input nor an invalid byte follows buf[valid]. */
  final boolean more() {
    return !eof && !invalid;
  }

  /** The text buf[from..to), which stands at the line and column; up to buf[valid) it is checked for UTF-8. */
  final Source source(int from, int to, int line, int column) {
    return new Source(buf, from, to, line, column, to <= valid);
  }
}
