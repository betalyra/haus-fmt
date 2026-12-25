package org.hausfmt;

import java.util.Iterator;

/**
 * Writes values in the compact or minimised layout (spec §11): each top-level value on a line of
 * its own, followed by a comma in a stream. These layouts make no decisions about lines.
 */
final class LineWriter {
  private final Output out;
  private final StringBuilder b;
  private final boolean minimised;

  LineWriter(Output out, boolean minimised) {
    this.out = out;
    this.b = out.b;
    this.minimised = minimised;
  }

  /** Writes values as a file; {@code told}: a stream, so a comma after a single value too. */
  void file(Iterator<? extends Value> values, boolean told) {
    boolean stream = told;
    while (values.hasNext()) {
      value(values.next());
      stream |= values.hasNext();
      if (stream) {
        out.comma();
      }
      b.append('\n');
      out.sync();
    }
  }

  /** A value on one line in the compact layout: for {@link Value#toString}. */
  static String toText(Value v) {
    Output out = new Output(null);
    new LineWriter(out, false).value(v);
    return out.end();
  }

  private void separator() {
    b.append(minimised ? "," : ", ");
  }

  private void space() {
    if (!minimised) {
      b.append(' ');
    }
  }

  // The kinds by their classes, the most common first: a class test is cheaper than kind(), which
  // each kind implements.
  void value(Value v) {
    if (v instanceof Value.Text) {
      out.quoted(((Value.Text) v).value());
    } else if (v instanceof Value.Number) {
      b.append(((Value.Number) v).literal());
    } else if (v instanceof Value.Record) {
      fields((Value.Record) v);
    } else if (v instanceof Value.Variant) {
      variant((Value.Variant) v);
    } else if (v instanceof Value.Array) {
      items('[', ']', ((Value.Array) v).unsafeItems());
    } else {
      out.bytes((Value.Bytes) v);
    }
    out.sync();
  }

  private void variant(Value.Variant v) {
    out.text(v.tag());
    if (v.size() == 0) {
      return;
    }
    Value.Record payload = v.payload();
    if (payload != null) {
      space();
      fields(payload);
    } else {
      items('(', ')', v.unsafeArgs());
    }
  }

  /** Writes the elements of an array or the arguments of a payload. */
  private void items(char open, char closer, Value[] vs) {
    b.append(open);
    for (int i = 0; i < vs.length; i++) {
      if (i > 0) {
        separator();
      }
      value(vs[i]);
    }
    b.append(closer);
  }

  /** Writes the fields of a record, also a record payload. */
  private void fields(Value.Record r) {
    if (r.size() == 0) {
      b.append("{}");
      return;
    }
    b.append('{');
    space();
    boolean bare = r.bareKeys();
    for (int i = 0; i < r.size(); i++) {
      if (i > 0) {
        separator();
      }
      if (bare) {
        out.text(r.keyAt(i));
      } else {
        out.key(r.keyAt(i));
      }
      b.append(':');
      space();
      value(r.valueAt(i));
    }
    space();
    b.append('}');
  }
}
