package org.hausfmt;

import java.util.ArrayList;
import java.util.List;
import java.util.TreeMap;
import java.util.function.Supplier;

/**
 * What to point out about a schema's files (spec §14): the first 200 in the order of the files and,
 * within a file, in source order. One past them is only counted: nothing is made for it.
 */
final class SchemaWarnings {
  /** The most warnings reported for one schema, all its files together. */
  static final int MAX = 200;

  /** A place, and how the warnings at it were found: the use of a deprecated type is the last of them. */
  private record At(int unit, int pos, boolean deprecated, int found) implements Comparable<At> {
    @Override
    public int compareTo(At o) {
      int c = Integer.compare(unit, o.unit);
      c = c != 0 ? c : Integer.compare(pos, o.pos);
      c = c != 0 ? c : Boolean.compare(deprecated, o.deprecated);
      return c != 0 ? c : Integer.compare(found, o.found);
    }
  }

  private record Note(ErrorCode code, String reason) {}

  private final TreeMap<At, Note> kept = new TreeMap<>();
  private int found;

  /** Adds a warning at {@code pos} of file {@code unit}, whose reason is made only if it is kept. */
  void add(int unit, int pos, ErrorCode code, Supplier<String> reason) {
    At at = new At(unit, pos, code == ErrorCode.DEPRECATED, found++);
    if (kept.size() == MAX) {
      if (kept.lastKey().compareTo(at) < 0) {
        return;
      }
      kept.pollLastEntry();
    }
    kept.put(at, new Note(code, reason.get()));
  }

  /** How many are left out. */
  int leftOut() {
    return found - kept.size();
  }

  /** Those of file {@code unit}, whose text is {@code text}, in source order. */
  List<HausException> of(int unit, String text) {
    var notes = kept.subMap(new At(unit, 0, false, 0), new At(unit + 1, 0, false, 0));
    int[] places = notes.keySet().stream().mapToInt(At::pos).toArray();
    int[][] at = SchemaSyntax.lineCols(text, places);
    List<HausException> out = new ArrayList<>(places.length);
    for (Note n : notes.values()) {
      int[] lc = at[out.size()];
      out.add(new HausException(n.code, n.reason, lc[0], lc[1], null, null, null));
    }
    return out;
  }
}
