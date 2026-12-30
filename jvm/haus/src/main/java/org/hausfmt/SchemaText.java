package org.hausfmt;

/**
 * Text from schemas and data in the messages of schema errors (spec §9.2): never repeated
 * unescaped, and cut when long.
 */
final class SchemaText {
  private SchemaText() {}

  private static final int MESSAGE_CHARS = 40;
  private static final int PATH_CHARS = 256;

  /**
   * Text from a file for a message, without quotes around it: control and bidirectional
   * characters escaped as <code>&#92;u{…}</code>, at most 40 characters, cut with an ellipsis.
   */
  static String quote(String text) {
    return quote(text, MESSAGE_CHARS);
  }

  /** The module of an import, or the path of a file, as {@link #quote} but at up to 256 characters (spec §9, item 2). */
  static String module(String module) {
    return quote(module, PATH_CHARS);
  }

  private static String quote(String text, int most) {
    StringBuilder b = new StringBuilder();
    int total = 0;
    int i = 0;
    int cut = -1; // the length of b when the next piece would pass 39 characters
    while (i < text.length()) {
      int cp = text.codePointAt(i);
      i += Character.charCount(cp);
      if (Character.isSurrogate((char) cp) && cp <= 0xFFFF) {
        cp = 0xFFFD;
      }
      String piece = isControlOrBidi(cp) ? String.format("\\u{%X}", cp) : new String(Character.toChars(cp));
      int n = piece.codePointCount(0, piece.length());
      if (cut < 0 && total + n > most - 1) {
        cut = b.length();
      }
      b.append(piece);
      total += n;
      if (total > most) {
        b.setLength(cut);
        return b.append('…').toString();
      }
    }
    return b.toString();
  }

  private static boolean isControlOrBidi(int r) {
    return r < 0x20 || r >= 0x7f && r <= 0x9f || r == 0x61c || r == 0x200e || r == 0x200f
        || r >= 0x202a && r <= 0x202e || r >= 0x2066 && r <= 0x2069 || r == 0x2028 || r == 0x2029;
  }

  /** The most characters of a text that messages show whole (spec/rules.md §4.1, spec §14). */
  static final int AUTHORS_TEXT = 512;

  /**
   * The first character of a text that a schema's author wrote to be shown ({@code by}, {@code
   * otherwise}, the advice of {@code @deprecated}) that it may not hold: a control character, a
   * bidirectional control, U+2028 or U+2029 (spec/rules.md §4.1); -1 if there is none.
   */
  static int notShown(String text) {
    return text.chars().filter(c -> c <= 0x1f || c >= 0x7f && c <= 0x9f || c >= 0x202a && c <= 0x202e
        || c >= 0x2066 && c <= 0x2069 || c == 0x2028 || c == 0x2029).findFirst().orElse(-1);
  }

  /** Whether such a text says nothing: it is empty or holds only spaces, which it may not. */
  static boolean isBlank(String text) {
    return text.chars().allMatch(c -> c == ' ');
  }

  /** Whether such a text has more characters than messages show. */
  static boolean tooLong(String text) {
    return text.length() > AUTHORS_TEXT && text.codePointCount(0, text.length()) > AUTHORS_TEXT;
  }

  /** A key as data writes it, for a message: bare if it can be, else quoted. */
  static String quoteKey(String k) {
    if (Scan.isIdent(k)) {
      return k;
    }
    StringBuilder b = new StringBuilder();
    Quoting.appendQuoted(b, k);
    return quote(b.toString());
  }

  /** A string from the data, quoted for a message: {@code "lots"}. */
  static String quoted(String s) {
    return "\"" + quote(s).replace("\\", "\\\\").replace("\"", "\\\"") + "\"";
  }
}
