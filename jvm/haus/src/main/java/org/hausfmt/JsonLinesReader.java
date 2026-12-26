package org.hausfmt;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.util.ArrayList;
import java.util.List;

/**
 * Reads JSON Lines (spec §16, "Streams"): one JSON text per value, each followed by a line feed,
 * holding one line at a time. A missing line feed after the last value and CR LF line ends are
 * accepted; an empty line is an error ({@code json-syntax}). A byte order mark is ignored only at
 * the start of the stream. A line, its end not counted, has at most {@link Limits#maxTextLength()}
 * characters ({@code text-too-long}). Errors in a line's text have its line; errors with a path
 * have the index of the line's value first, {@code $[3]}. Made by {@link
 * HausJson#hausJsonLinesReader}, {@link HausJson#importJsonLinesReader} and {@link
 * SchemaType#jsonLinesReader}.
 *
 * @param <T> what it gives: {@link Value}, or {@link Decoded} for lines read with a schema type
 */
public final class JsonLinesReader<T> extends ValueReader<T> {
  /** Reads one line's JSON text, the line {@code index} (0-based) of the stream. */
  interface Converter<T> {
    T convert(Source line, int index);
  }

  private final Converter<T> converter;
  private int index;

  JsonLinesReader(InputStream in, Limits lim, Converter<T> converter) {
    super(in, lim);
    this.converter = converter;
  }

  /** Every value of a whole text, or the first error. */
  static <T> List<T> readAll(String text, Limits lim, Converter<T> converter) {
    JsonLinesReader<T> r = new JsonLinesReader<>(new ByteArrayInputStream(Source.utf8(text)), lim, converter);
    List<T> values = new ArrayList<>();
    r.forEachRemaining(values::add);
    return values;
  }

  @Override
  T readNext() throws IOException {
    int end; // of the line, or of the text so far
    while (true) {
      if (index == 0 && pos == start && Scan.isBom(buf, start, valid)) {
        pos += Scan.BOM_BYTES.length; // no character of the line
      }
      end = pos;
      while (end < valid && buf[end] != '\n') {
        end++;
      }
      boolean whole = end < valid || eof && !invalid;
      // The carriage return of a line's end isn't counted; at the end of a piece, it may be one,
      // but not before a byte that isn't UTF-8.
      boolean cut = invalid && end == valid;
      int counted = !cut && end > pos && buf[end - 1] == '\r' ? end - 1 : end;
      if (over(counted)) {
        throw tooLong("a line of more than " + lim.maxTextLength() + " characters");
      }
      if (whole) {
        break;
      }
      if (invalid) {
        throw source(start, len, index + 1, 1).error(new SyntaxError(valid, ErrorCode.INVALID_UTF8, "invalid UTF-8"));
      }
      chars += count(pos, counted);
      pos = counted;
      fill();
    }
    boolean fed = end < valid;
    int bom = index == 0 && Scan.isBom(buf, start, valid) ? Scan.BOM_BYTES.length : 0;
    if (!fed && start + bom == len) {
      return null; // a byte order mark alone is no line
    }
    int from = start;
    int to = end > from && buf[end - 1] == '\r' ? end - 1 : end;
    start = fed ? end + 1 : end;
    pos = start;
    chars = 0;
    int n = index++;
    if (to == from) {
      throw new HausException(ErrorCode.JSON_SYNTAX, "an empty line in JSON Lines", n + 1, 1, null, "a JSON value", "end of line");
    }
    try {
      return converter.convert(source(from, to, n + 1, 1), n);
    } catch (HausException e) {
      throw inLine(e, n);
    }
  }

  @Override
  HausException tooLong(String reason) {
    int bom = index == 0 && Scan.isBom(buf, start, valid) ? 1 : 0;
    return new HausException(ErrorCode.TEXT_TOO_LONG, reason, index + 1, 1 + bom, null, null, null);
  }

  /** Places an error of line n (0-based) of the stream: an error with a path gets the line's index first. */
  static HausException inLine(HausException e, int n) {
    if (e.line() > 0) {
      return e;
    }
    String prefix = "$[" + n + "]";
    return e.withPath(e.path() == null ? prefix : Path.under(prefix, e.path()));
  }
}
