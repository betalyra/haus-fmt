package org.hausfmt;

import java.util.Arrays;

/**
 * The place of the value being written or read (spec §15): steps from {@code $}, kept as steps
 * and written out only for an error: {@code .key} for an identifier, {@code ["key"]} with the key
 * in canonical form otherwise, {@code [i]} for an index.
 */
final class Path {
  /** The key of each step, or null for an index. */
  private String[] keys = new String[16];

  private int[] indexes = new int[16];
  private int size;
  /** The path the steps start from, such as {@code $[3]}; {@code $} by default. */
  private final String root;

  Path() {
    this("$");
  }

  Path(String root) {
    this.root = root;
  }

  void key(String key) {
    push(key, -1);
  }

  void index(int index) {
    push(null, index);
  }

  private void push(String key, int index) {
    if (size == keys.length) {
      keys = Arrays.copyOf(keys, 2 * size);
      indexes = Arrays.copyOf(indexes, 2 * size);
    }
    keys[size] = key;
    indexes[size++] = index;
  }

  void pop() {
    keys[--size] = null;
  }

  // ── Writing host objects ──

  /** The object at each step, of those being written. */
  private Object[] hosts;
  /** The most characters to write, and those of the parts written so far. */
  private long most;

  private long written;

  /** Starts writing {@code root}, a host object, as at most {@code most} characters of haus text. */
  void writing(int most) {
    this.hosts = new Object[Limits.MAX_SUPPORTED_DEPTH + 1];
    this.most = most;
    this.written = 0;
  }

  /**
   * Enters {@code host}, the object at this place: deeper than any depth limit, it is {@code
   * cyclic-value} if it contains itself, and else {@code nesting-too-deep} (spec §9, item 8). Returns
   * the characters written before it, for {@link #wrote}.
   */
  long enter(Object host) {
    if (size > Limits.MAX_SUPPORTED_DEPTH) {
      for (int i = 0; i < size - 1; i++) {
        for (int j = 0; j < i; j++) {
          if (hosts[i] == hosts[j] && hosts[i] != null) {
            truncate(j + 1);
            throw error(ErrorCode.CYCLIC_VALUE, "a value that contains itself has no finite text");
          }
        }
      }
      throw error(ErrorCode.NESTING_TOO_DEEP, "nesting deeper than " + Limits.MAX_SUPPORTED_DEPTH + " levels");
    }
    hosts[size - 1] = host;
    return written;
  }

  /**
   * Counts {@code v}, just written: objects that stand in many places can take more text than there
   * is memory, so writing stops at the text limit ({@code text-too-long}, at the root).
   */
  void wrote(long before, Value v) {
    written = before + ValueBuilder.lengthOf(v);
    if (written > most) {
      truncate(0);
      throw error(ErrorCode.TEXT_TOO_LONG, "the value written out is longer than " + most + " characters, the text limit");
    }
  }

  /** The number of steps. */
  int size() {
    return size;
  }

  /** Drops the steps after the first {@code n}. */
  void truncate(int n) {
    Arrays.fill(keys, n, size, null);
    size = n;
  }

  void clear() {
    Arrays.fill(keys, 0, size, null);
    size = 0;
  }

  @Override
  public String toString() {
    StringBuilder b = new StringBuilder(root);
    for (int i = 0; i < size; i++) {
      if (keys[i] == null) {
        b.append('[').append(indexes[i]).append(']');
      } else {
        Quoting.appendPathKey(b, keys[i]);
      }
    }
    return b.toString();
  }

  /** An error at this place. */
  HausException error(ErrorCode code, String reason) {
    return HausException.at(toString(), code, reason);
  }

  /** The most characters of a key in the path that a message shows, escapes as written (spec §15). */
  private static final int SHOWN = 40;

  /**
   * A path as a message shows it: a key of more than {@link #SHOWN} characters is cut, with {@code
   * …} in the place of its end, and never inside an escape.
   */
  static String shown(String path) {
    StringBuilder b = new StringBuilder();
    int i = 0;
    while (i < path.length()) {
      char c = path.charAt(i);
      boolean quoted = path.startsWith("[\"", i);
      if (c != '.' && !quoted) {
        b.append(c);
        i++;
        continue;
      }
      int start = i + (quoted ? 2 : 1);
      b.append(path, i, start);
      int cut = start; // where the key is cut, if it is longer than SHOWN
      int n = 0;
      i = start;
      while (i < path.length() && (quoted ? path.charAt(i) != '"' : path.charAt(i) != '.' && path.charAt(i) != '[')) {
        int end = i + Character.charCount(path.codePointAt(i));
        int width = 1;
        if (path.charAt(i) == '\\') {
          end = path.charAt(i + 1) == 'u' ? path.indexOf('}', i) + 1 : i + 2;
          width = end - i;
        }
        n += width;
        if (n < SHOWN) {
          cut = end;
        }
        i = end;
      }
      b.append(path, start, n > SHOWN ? cut : i).append(n > SHOWN ? "…" : "");
    }
    return b.toString();
  }

  /** {@code $} followed by the steps of {@code path} after its own {@code $}: {@code $[3]} and {@code $.a} give {@code $[3].a}. */
  static String under(String prefix, String path) {
    return prefix + path.substring(1);
  }
}
