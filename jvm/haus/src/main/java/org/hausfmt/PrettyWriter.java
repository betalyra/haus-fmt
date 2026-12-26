package org.hausfmt;

import java.util.IdentityHashMap;
import java.util.Iterator;
import java.util.Map;

/**
 * Writes values built in code in the pretty layout (spec §11), as {@link Printer} writes a file
 * that was read. It holds the open containers and what it measured for one line.
 */
final class PrettyWriter {
  private final Output out;
  private final StringBuilder b;
  /** Writes what fits on one line. */
  private final LineWriter line;
  private final int indent;
  private final int width;
  /**
   * The widths on one line of the containers measured last, -1 for one that is never written on
   * one: a container too wide for its line has those of the containers in it measured.
   */
  private final Map<Value, Integer> widths = new IdentityHashMap<>();

  PrettyWriter(Output out, int indent, int width) {
    this.out = out;
    this.b = out.b;
    this.line = new LineWriter(out, false);
    this.indent = indent;
    this.width = width;
  }

  /** Writes values as a file; {@code told}: a stream, so a comma after a single value too. */
  void file(Iterator<? extends Value> values, boolean told) {
    boolean stream = told;
    boolean multiline = false;
    while (values.hasNext()) {
      Value v = values.next();
      if (multiline) {
        b.append('\n'); // a blank line after a value of several lines
      }
      stream |= values.hasNext();
      multiline = value(v, 0, 0, stream ? 1 : 0);
      if (stream) {
        out.comma();
      }
      b.append('\n');
      out.sync();
    }
  }

  /**
   * Writes a value that starts at column {@code col} (in code points), with {@code suffix}
   * characters to follow it on its last line; whether it took more than one line.
   */
  private boolean value(Value v, int level, long col, int suffix) {
    switch (v.kind()) {
      case STRING -> {
        String s = ((Value.Text) v).value();
        if (s.indexOf('\n') >= 0) {
          out.blockString(s, (level + 1) * indent);
          return true;
        }
      }
      case RECORD -> {
        return fields((Value.Record) v, level);
      }
      case ARRAY -> {
        Value[] items = ((Value.Array) v).unsafeItems();
        if (items.length > 0 && !fits(v, width - col - suffix)) {
          items('[', ']', items, level);
          return true;
        }
      }
      case VARIANT -> {
        Value.Variant x = (Value.Variant) v;
        if (x.payload() != null) {
          out.text(x.tag());
          b.append(' ');
          return fields(x.payload(), level);
        }
        if (x.size() > 0 && !fits(v, width - col - suffix)) {
          out.text(x.tag());
          items('(', ')', x.unsafeArgs(), level);
          return true;
        }
      }
      default -> { }
    }
    line.value(v);
    return false;
  }

  /** Writes the elements of an array or the arguments of a payload, one a line. */
  private void items(char open, char closer, Value[] items, int level) {
    b.append(open).append('\n');
    int in = (level + 1) * indent;
    for (Value v : items) {
      out.spaces(in);
      value(v, level + 1, in, 1);
      b.append(",\n");
      out.sync();
    }
    out.spaces(level * indent);
    b.append(closer);
  }

  /** Writes the fields of a record, also a record payload, one a line; whether there is any. */
  private boolean fields(Value.Record r, int level) {
    if (r.size() == 0) {
      b.append("{}");
      return false;
    }
    b.append("{\n");
    int in = (level + 1) * indent;
    for (int i = 0; i < r.size(); i++) {
      String key = r.keyAt(i);
      boolean bare = r.bareKeys() || Scan.isIdent(key);
      out.spaces(in);
      if (bare) {
        out.text(key);
      } else {
        out.quoted(key);
      }
      b.append(": ");
      value(r.valueAt(i), level + 1, in + (bare ? key.length() : (long) Quoting.quotedLength(key)) + 2, 1);
      b.append(",\n");
      out.sync();
    }
    out.spaces(level * indent);
    b.append('}');
    return true;
  }

  /** Whether a container is written on one line in {@code room} characters. */
  private boolean fits(Value v, long room) {
    // On one line it is at least as long as its canonical form: so no more is looked at than fits.
    if (ValueBuilder.lengthOf(v) > room) {
      return false;
    }
    int w;
    if (v instanceof Value.Array a && !widths.containsKey(v)) {
      w = sum(a.unsafeItems(), true); // it holds no container that is measured again
    } else {
      if (!widths.containsKey(v)) {
        widths.clear();
      }
      w = lineWidth(v);
    }
    return w >= 0 && w <= room;
  }

  /**
   * The width of a value on one line, or -1 if it is never written on one: it holds a record with
   * fields, an array of more than scalars, or a string with line feeds.
   */
  private int lineWidth(Value v) {
    if (v instanceof Value.Array a) {
      return a.size() == 0 ? 2 : widths.computeIfAbsent(v, k -> sum(a.unsafeItems(), true));
    }
    if (v instanceof Value.Variant x && x.size() > 0 && x.payload() == null) {
      Integer known = widths.get(v);
      if (known == null) {
        int args = sum(x.unsafeArgs(), false);
        known = args < 0 ? -1 : x.tag().length() + args;
        widths.put(v, known);
      }
      return known;
    }
    if (v instanceof Value.Record r) {
      return r.size() == 0 ? 2 : -1;
    }
    if (v instanceof Value.Variant x && x.payload() != null) {
      return x.payload().size() == 0 ? x.tag().length() + 3 : -1;
    }
    return scalarWidth(v);
  }

  /** The width of a scalar (spec §11) on one line, or -1 for another value. */
  private static int scalarWidth(Value v) {
    if (v instanceof Value.Text t) {
      return t.value().indexOf('\n') >= 0 ? -1 : ValueBuilder.lengthOf(v);
    }
    if (v instanceof Value.Array || v instanceof Value.Record) {
      return -1;
    }
    if (v instanceof Value.Variant x && x.size() > 0) {
      if (x.payload() != null) {
        return -1;
      }
      int args = 2 + 2 * (x.size() - 1);
      for (Value a : x.unsafeArgs()) {
        int w = scalarWidth(a);
        if (w < 0) {
          return -1;
        }
        args += w;
      }
      return x.tag().length() + args;
    }
    return ValueBuilder.lengthOf(v);
  }

  /** The width of values in brackets, with a comma and a space between them, or -1. */
  private int sum(Value[] items, boolean scalars) {
    int n = 2 + 2 * (items.length - 1);
    for (Value v : items) {
      int w = scalars ? scalarWidth(v) : lineWidth(v);
      if (w < 0) {
        return -1;
      }
      n += w;
    }
    return n;
  }
}
