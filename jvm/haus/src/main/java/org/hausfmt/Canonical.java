package org.hausfmt;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayDeque;
import java.util.List;

/**
 * The canonical form (spec §12): one exact text per value, so that two values are equal exactly
 * when their canonical forms are identical. Records are sorted by key code points, numbers
 * normalized and in decimal, and there is no whitespace outside strings.
 *
 * <p>The canonical form, hashing, equality and order work at any depth: they walk a value with a
 * stack of their own, not the thread's, so the depth is bounded only by memory.
 */
final class Canonical {
  private final Output out;
  private final StringBuilder b;

  private Canonical(Output out) {
    this.out = out;
    this.b = out.b;
  }

  static void write(Output out, Value v) {
    new Canonical(out).value(v);
  }

  /** The SHA-256 digest of the values' canonical forms joined by {@code ,} (spec §12, {@code hashAll}), as 64 lowercase hex digits. */
  static String hash(List<Value> values) {
    MessageDigest digest;
    try {
      digest = MessageDigest.getInstance("SHA-256");
    } catch (NoSuchAlgorithmException e) {
      throw new IllegalStateException("every Java platform has SHA-256", e);
    }
    Output out = new Output(new DigestSink(digest));
    for (int i = 0; i < values.size(); i++) {
      if (i > 0) {
        out.b.append(',');
      }
      write(out, values.get(i));
    }
    out.end();
    StringBuilder hex = new StringBuilder(64);
    WriteCheck.appendHex(hex, digest.digest(), 0, digest.getDigestLength());
    return hex.toString();
  }

  /** A sink that adds the UTF-8 bytes of the text to a digest. */
  private record DigestSink(MessageDigest digest) implements Appendable {
    @Override
    public Appendable append(CharSequence text) {
      digest.update(text.toString().getBytes(StandardCharsets.UTF_8));
      return this;
    }

    @Override
    public Appendable append(CharSequence text, int start, int end) {
      return append(text.subSequence(start, end));
    }

    @Override
    public Appendable append(char c) {
      return append(String.valueOf(c));
    }
  }

  /**
   * Orders values by the UTF-8 bytes of their canonical forms, shorter first when one is a prefix
   * of the other (spec §12).
   */
  static int compare(Value x, Value y) {
    return Scan.compareCodePoints(Output.text(out -> write(out, x)), Output.text(out -> write(out, y)));
  }

  /**
   * A container being written: its items, or a record's keys in code point order, the next one
   * to write, and its closing bracket.
   */
  private static final class Frame {
    final Value[] items;
    final Value.Record record;
    final int[] order;
    final char closer;
    int next;

    Frame(Value[] items, char closer) {
      this.items = items;
      this.record = null;
      this.order = null;
      this.closer = closer;
    }

    Frame(Value.Record record) {
      this.items = null;
      this.record = record;
      this.order = sortedOrder(record.unsafeKeys(), record.bareKeys());
      this.closer = '}';
    }

    int size() {
      return items != null ? items.length : order.length;
    }
  }

  /**
   * Writes a value with a stack of its own rather than recursion, so that any depth works (spec
   * §12): the depth is bounded only by memory, never by the thread's stack.
   */
  private void value(Value root) {
    ArrayDeque<Frame> stack = new ArrayDeque<>();
    Value v = root;
    while (true) {
      out.sync();
      Frame opened = null;
      if (v instanceof Value.Text t) {
        out.quoted(t);
      } else if (v instanceof Value.Number n) {
        b.append(n.literal());
      } else if (v instanceof Value.Record r) {
        b.append('{');
        opened = new Frame(r);
      } else if (v instanceof Value.Array a) {
        b.append('[');
        opened = new Frame(a.unsafeItems(), ']');
      } else if (v instanceof Value.Variant x) {
        out.text(x.tag());
        if (x.payload() != null) {
          b.append('{');
          opened = new Frame(x.payload());
        } else if (x.size() > 0) {
          b.append('(');
          opened = new Frame(x.unsafeArgs(), ')');
        }
      } else {
        out.bytes((Value.Bytes) v);
      }
      if (opened != null) {
        if (opened.size() == 0) {
          b.append(opened.closer);
        } else {
          stack.push(opened);
        }
      }
      // The next value: the next item of the innermost container not done, after closing those done.
      v = null;
      while (v == null) {
        Frame top = stack.peek();
        if (top == null) {
          return;
        }
        if (top.next == top.size()) {
          b.append(top.closer);
          stack.pop();
          continue;
        }
        if (top.next > 0) {
          b.append(',');
        }
        int at = top.next++;
        if (top.items != null) {
          v = top.items[at];
        } else {
          v = field(top.record, top.order[at]);
        }
      }
    }
  }

  /** Writes the key of field i of a record and its colon, and returns the field's value. */
  private Value field(Value.Record r, int i) {
    String key = r.unsafeKeys()[i];
    if (r.bareKeys()) {
      out.text(key);
    } else {
      out.key(key);
    }
    b.append(':');
    return r.valueAt(i);
  }

  /** A pair of containers being compared by {@link #equal}, and the next item to compare. */
  private static final class Pair {
    final Value[] xs;
    final Value[] ys;
    final Value.Record rx;
    final Value.Record ry;
    int next;

    Pair(Value[] xs, Value[] ys, Value.Record rx, Value.Record ry) {
      this.xs = xs;
      this.ys = ys;
      this.rx = rx;
      this.ry = ry;
    }

    int size() {
      return xs != null ? xs.length : rx.size();
    }
  }

  /**
   * Haus equality (spec §2), with a stack of its own rather than recursion, so that any depth
   * works: numbers by their normalized literals, strings by code points, records by their keys and
   * values whatever the order, variants by tag and arguments.
   */
  static boolean equal(Value x, Value y) {
    ArrayDeque<Pair> stack = new ArrayDeque<>();
    while (true) {
      if (x != y) {
        if (y == null || x.kind() != y.kind()) {
          return false;
        }
        Pair opened = null;
        switch (x.kind()) {
          case NUMBER:
          case STRING:
          case BYTES:
            if (!x.equals(y)) {
              return false;
            }
            break;
          case ARRAY:
            opened = new Pair(((Value.Array) x).unsafeItems(), ((Value.Array) y).unsafeItems(), null, null);
            break;
          case RECORD:
            opened = new Pair(null, null, (Value.Record) x, (Value.Record) y);
            if (opened.rx.size() != opened.ry.size()) {
              return false;
            }
            break;
          case VARIANT:
            Value.Variant vx = (Value.Variant) x;
            Value.Variant vy = (Value.Variant) y;
            if (!vx.tag().equals(vy.tag())) {
              return false;
            }
            opened = new Pair(vx.unsafeArgs(), vy.unsafeArgs(), null, null);
            break;
        }
        if (opened != null) {
          if (opened.xs != null && opened.xs.length != opened.ys.length) {
            return false;
          }
          if (opened.size() > 0) {
            stack.push(opened);
          }
        }
      }
      // The next pair: the next items of the innermost containers not done.
      x = null;
      while (x == null) {
        Pair top = stack.peek();
        if (top == null) {
          return true;
        }
        if (top.next == top.size()) {
          stack.pop();
          continue;
        }
        int at = top.next++;
        if (top.xs != null) {
          x = top.xs[at];
          y = top.ys[at];
        } else {
          x = top.rx.valueAt(at);
          y = top.ry.get(top.rx.unsafeKeys()[at]);
        }
      }
    }
  }

  /** Keys sorted by insertion before runs of them are merged. */
  private static final int RUN = 8;

  /**
   * The places of the keys in code point order: runs of a few keys sorted by insertion, then merged.
   * {@code ascii}: whether all are known to be, whose order is that of their UTF-16 units.
   */
  private static int[] sortedOrder(String[] keys, boolean ascii) {
    int n = keys.length;
    int[] order = new int[n];
    for (int from = 0; from < n; from += RUN) {
      for (int i = from; i < Math.min(n, from + RUN); i++) {
        int j = i;
        for (; j > from && compare(keys[order[j - 1]], keys[i], ascii) > 0; j--) {
          order[j] = order[j - 1];
        }
        order[j] = i;
      }
    }
    int[] merged = n > RUN ? new int[n] : null;
    for (long run = RUN; run < n; run *= 2) {
      for (long from = 0; from < n; from += 2 * run) {
        merge(keys, ascii, order, merged, (int) from, (int) Math.min(n, from + run), (int) Math.min(n, from + 2 * run));
      }
      int[] swap = order;
      order = merged;
      merged = swap;
    }
    return order;
  }

  /** Merges the sorted {@code order[from..middle)} and {@code order[middle..to)} into the same places of {@code out}. */
  private static void merge(String[] keys, boolean ascii, int[] order, int[] out, int from, int middle, int to) {
    int i = from;
    int j = middle;
    if (middle == to || compare(keys[order[middle - 1]], keys[order[middle]], ascii) <= 0) {
      System.arraycopy(order, from, out, from, to - from); // in order already
      return;
    }
    for (int k = from; k < to; k++) {
      out[k] = j == to || i < middle && compare(keys[order[i]], keys[order[j]], ascii) <= 0 ? order[i++] : order[j++];
    }
  }

  private static int compare(String a, String b, boolean ascii) {
    return ascii ? a.compareTo(b) : Scan.compareCodePoints(a, b);
  }
}
