package org.hausfmt;

import java.util.List;
import org.hausfmt.Syntax.Comment;
import org.hausfmt.Syntax.Form;
import org.hausfmt.Syntax.Item;
import org.hausfmt.Syntax.Node;

/** Writes a syntax tree in one of the layouts of spec §11. */
final class Printer {
  private final Output out;
  private final StringBuilder b;
  private final int indent;
  private final int width;
  private final Layout layout;

  private Printer(Output out, FormatOptions options) {
    this.out = out;
    this.b = out.b;
    this.indent = options.indent();
    this.width = options.width();
    this.layout = options.layout();
  }

  /**
   * Writes the file in the layout of {@code options} to {@code sink}, or returns the text if that is
   * null. It is {@code text-too-long} over the text limit: that of the whole text, or of each item
   * when the options say that the file is a stream (spec §11, "Sizes").
   */
  static String print(Syntax.File f, FormatOptions options, Appendable sink) {
    Output out = new Output(sink, options.limits().maxTextLength(), options.stream());
    new Printer(out, options).file(f, options.stream() || f.items.size() > 1);
    return out.end();
  }

  private void file(Syntax.File f, boolean stream) {
    if (layout != Layout.PRETTY) {
      for (Item it : f.items) {
        compact(it.node);
        if (stream) {
          out.comma();
        }
        b.append('\n');
        out.sync();
      }
      return;
    }
    boolean[] first = {true};
    boolean multiline = false;
    for (int i = 0; i < f.items.size(); i++) {
      Item it = f.items.get(i);
      leading(it, 0, first, i > 0 && multiline);
      multiline = entry(it, 0, stream);
    }
    comments(f.dangling, 0, first);
  }

  // ── Pretty ──

  /** Writes a blank line if one is wanted and this isn't the first thing in its container. */
  private void blankLine(boolean blank, boolean[] first) {
    if (blank && !first[0]) {
      b.append('\n');
    }
    first[0] = false;
  }

  private void writeIndent(int level) {
    out.spaces(level * indent);
  }

  private void commentLine(Comment c, int level) {
    writeIndent(level);
    out.text(c.text);
    b.append('\n');
    out.sync();
  }

  /** Writes comments on lines of their own. */
  private void comments(List<Comment> cs, int level, boolean[] first) {
    for (Comment c : cs) {
      blankLine(c.blank(), first);
      commentLine(c, level);
    }
  }

  /** Writes the comments above an item and the blank line before it; {@code force} asks for a blank line before whatever comes first. */
  private void leading(Item it, int level, boolean[] first, boolean force) {
    for (int i = 0; i < it.leading.size(); i++) {
      Comment c = it.leading.get(i);
      blankLine(c.blank() || force && i == 0, first);
      commentLine(c, level);
    }
    blankLine(it.blank || force && it.leading.isEmpty(), first);
  }

  /** Writes an item on its line(s) in the pretty layout; whether its value took more than one line. */
  private boolean entry(Item it, int level, boolean comma) {
    writeIndent(level);
    long col = level * indent;
    if (it.keyed()) {
      if (Scan.isIdent(it.key)) {
        out.text(it.key);
        col += it.key.length();
      } else {
        out.quoted(it.key);
        col += Quoting.quotedLength(it.key);
      }
      b.append(": ");
      col += 2;
    }
    boolean multiline = value(it.node, level, col, comma ? 1 : 0);
    if (comma) {
      if (level == 0) {
        out.comma();
      } else {
        b.append(',');
      }
    }
    for (Comment c : it.trailing) {
      b.append(' ');
      out.text(c.text);
    }
    b.append('\n');
    out.sync();
    return multiline;
  }

  /**
   * Writes a value in the pretty layout, starting at column {@code col} (in code points), with
   * {@code suffix} characters to follow it on its last line; whether it took more than one line.
   */
  private boolean value(Node n, int level, long col, int suffix) {
    switch (n.value.kind()) {
      case STRING:
        String s = ((Value.Text) n.value).value();
        if (s.indexOf('\n') >= 0) {
          out.blockString(s, (level + 1) * indent);
          return true;
        }
        scalar(n);
        return false;
      case RECORD:
        return container('{', '}', n, level);
      case ARRAY:
        if (n.empty() || !fits(n, col + suffix)) {
          return container('[', ']', n, level);
        }
        compact(n);
        return false;
      case VARIANT:
        String tag = ((Value.Variant) n.value).tag();
        if (n.form == Form.PARENS && !fits(n, col + suffix)) {
          out.text(tag);
          return container('(', ')', n, level);
        }
        if (n.form == Form.BRACES) {
          out.text(tag);
          b.append(' ');
          return container('{', '}', n, level);
        }
        compact(n);
        return false;
      default:
        scalar(n);
        return false;
    }
  }

  /** Whether a value is written on one line, on which {@code taken} characters are taken. */
  private boolean fits(Node n, long taken) {
    int w = inlineWidth(n);
    return w >= 0 && taken + w <= width;
  }

  /** Writes a record, array or payload one entry per line; whether it has any, or a comment. */
  private boolean container(char open, char closer, Node n, int level) {
    if (n.empty()) {
      b.append(open).append(closer);
      return false;
    }
    b.append(open).append('\n');
    boolean[] first = {true};
    for (Item it : n.items) {
      leading(it, level + 1, first, false);
      entry(it, level + 1, true);
    }
    comments(n.dangling, level + 1, first);
    writeIndent(level);
    b.append(closer);
    return true;
  }

  /**
   * The width of a value written on one line in the compact layout, or −1 if the pretty layout
   * never writes it on one line: it holds a non-empty record, a non-scalar array, a multi-line
   * string or a comment.
   */
  private int inlineWidth(Node n) {
    if (n.inlineWidth == 0) {
      int w = measure(n);
      n.inlineWidth = w < 0 ? -1 : w + 1;
    }
    return n.inlineWidth < 0 ? -1 : n.inlineWidth - 1;
  }

  /**
   * The width of a scalar written on one line, or −1 if the value is not a scalar (spec §11) or
   * holds a comment.
   */
  private int scalarWidth(Node n) {
    if (n.scalarWidth == 0) {
      int w = measureScalar(n);
      n.scalarWidth = w < 0 ? -1 : w + 1;
    }
    return n.scalarWidth < 0 ? -1 : n.scalarWidth - 1;
  }

  private int measureScalar(Node n) {
    switch (n.value.kind()) {
      case STRING:
        String s = ((Value.Text) n.value).value();
        if (s.indexOf('\n') >= 0) {
          return -1;
        }
        return width(n);
      case RECORD:
      case ARRAY:
        return -1;
      case VARIANT:
        String tag = ((Value.Variant) n.value).tag();
        if (n.form == Form.BARE) {
          return tag.length();
        }
        if (n.form == Form.BRACES) {
          return -1;
        }
        if (!n.dangling.isEmpty()) {
          return -1;
        }
        int w = tag.length() + 2 + 2 * (n.items.size() - 1);
        for (Item it : n.items) {
          if (!it.leading.isEmpty() || !it.trailing.isEmpty()) {
            return -1;
          }
          int a = scalarWidth(it.node);
          if (a < 0) {
            return -1;
          }
          w += a;
        }
        return w;
      default:
        return width(n);
    }
  }

  private int measure(Node n) {
    switch (n.value.kind()) {
      case STRING:
        String s = ((Value.Text) n.value).value();
        if (s.indexOf('\n') >= 0) {
          return -1;
        }
        return width(n);
      case RECORD:
        return n.empty() ? 2 : -1;
      case ARRAY:
        if (n.empty()) {
          return 2;
        }
        if (n.items.isEmpty() || !n.dangling.isEmpty()) {
          return -1;
        }
        int aw = 2 + 2 * (n.items.size() - 1);
        for (Item it : n.items) {
          if (!it.leading.isEmpty() || !it.trailing.isEmpty()) {
            return -1;
          }
          int a = scalarWidth(it.node);
          if (a < 0) {
            return -1;
          }
          aw += a;
        }
        return aw;
      case VARIANT:
        String tag = ((Value.Variant) n.value).tag();
        if (n.form == Form.BARE) {
          return tag.length();
        }
        if (n.form == Form.BRACES) {
          return n.empty() ? tag.length() + 3 : -1;
        }
        if (!n.dangling.isEmpty()) {
          return -1;
        }
        int w = tag.length() + 2 + 2 * (n.items.size() - 1);
        for (Item it : n.items) {
          if (!it.leading.isEmpty() || !it.trailing.isEmpty()) {
            return -1;
          }
          int a = inlineWidth(it.node);
          if (a < 0) {
            return -1;
          }
          w += a;
        }
        return w;
      default:
        return width(n);
    }
  }

  /** The width of a number, byte string or single-line string, as {@link #scalar} writes it. */
  private static int width(Node n) {
    if (n.text == null) {
      return ValueBuilder.lengthOf(n.value);
    }
    int w = n.text.codePointCount(0, n.text.length());
    for (int i = 0; Quoting.hasSeparators(n.text) && i < n.text.length(); i++) {
      char c = n.text.charAt(i);
      if (c == Scan.LINE_SEPARATOR || c == Scan.PARAGRAPH_SEPARATOR) {
        w += 7; // eight characters escaped
      }
    }
    return w;
  }

  /** A number, byte string or single-line string: its spelling, or, without one, written from the value. */
  private void scalar(Node n) {
    if (n.text != null) {
      out.spelling(n.text);
    } else {
      out.quoted(((Value.Text) n.value).value());
    }
  }

  // ── Compact and minimised ──

  /** Writes a value on one line, in the compact or minimised layout. */
  private void compact(Node n) {
    boolean minimised = layout == Layout.MINIMISED;
    switch (n.value.kind()) {
      case RECORD:
        compactFields(n, minimised);
        break;
      case ARRAY:
        compactItems('[', ']', n, minimised);
        break;
      case VARIANT:
        out.text(((Value.Variant) n.value).tag());
        if (n.form == Form.BRACES) {
          if (!minimised) {
            b.append(' ');
          }
          compactFields(n, minimised);
        } else if (n.form == Form.PARENS) {
          compactItems('(', ')', n, minimised);
        }
        break;
      default:
        scalar(n);
    }
    out.sync();
  }

  private void compactItems(char open, char closer, Node n, boolean minimised) {
    b.append(open);
    for (int i = 0; i < n.items.size(); i++) {
      if (i > 0) {
        b.append(minimised ? "," : ", ");
      }
      compact(n.items.get(i).node);
    }
    b.append(closer);
  }

  private void compactFields(Node n, boolean minimised) {
    if (n.items.isEmpty()) {
      b.append("{}");
      return;
    }
    b.append(minimised ? "{" : "{ ");
    for (int i = 0; i < n.items.size(); i++) {
      if (i > 0) {
        b.append(minimised ? "," : ", ");
      }
      Item it = n.items.get(i);
      out.key(it.key);
      b.append(minimised ? ":" : ": ");
      compact(it.node);
    }
    b.append(minimised ? "}" : " }");
  }
}
