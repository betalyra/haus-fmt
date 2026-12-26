package org.hausfmt;

import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * What a schema costs to load (spec §14, "The load cost"): its entries, and the pairs of positions
 * of its patterns. Each part is added before the work it stands for, and refused, before that work,
 * when it would bring the cost over the budget. Counts saturate, far beyond the budget.
 */
final class LoadCost {
  /** The most a schema may cost to load. */
  static final long BUDGET = 1L << 24;

  /** What one entry costs. */
  static final long ENTRY = 32;

  /** Counts saturate here (spec/rules.md §7.1). */
  private static final long CAP = 1L << 40;

  /** Allows steps for what is paid. */
  private final LoadMeter meter;
  private long entries;
  private long pairs;

  /** A definition, and what it has cost: a type with all its instances and its rule. */
  private record Part(Object def, String name, long cost) {}

  /** How many definitions the message names. */
  private static final int NAMED = 3;

  /** The dearest definitions before this one, the dearest first: one more than are named, as this one can be among them. */
  private final Part[] dearest = new Part[NAMED + 1];
  /** The definition being paid for, with what it had cost before, and the total then. */
  private Part current;
  private long since;

  LoadCost(LoadMeter meter) {
    this.meter = meter;
  }

  /** The entries of the types and rules. */
  long entries() {
    return entries;
  }

  /** The sum of {@code P × (P + R)} over the uses of patterns (spec/rules.md §7.3). */
  long pairs() {
    return pairs;
  }

  long total() {
    return entries * ENTRY + pairs;
  }

  /** What is added from here on is for definition {@code def}, which has cost {@code before} already. */
  void enter(Object def, String name, long before) {
    long cost = current == null ? 0 : plus(current.cost, total() - since);
    if (cost > 0) {
      keep(new Part(current.def, current.name, cost));
    }
    current = new Part(def, name, before);
    since = total();
  }

  /** Puts a definition among the dearest, if it is one, after those that cost as much. */
  private void keep(Part p) {
    int i = 0;
    while (i < NAMED && dearest[i] != null && dearest[i].def != p.def) {
      i++;
    }
    if (dearest[i] != null && dearest[i].def != p.def && dearest[i].cost >= p.cost) {
      return;
    }
    for (; i > 0 && dearest[i - 1].cost < p.cost; i--) {
      dearest[i] = dearest[i - 1];
    }
    dearest[i] = p;
  }

  private String tooLarge(long cost) {
    List<String> before = new ArrayList<>();
    for (Part p : dearest) {
      if (p != null && before.size() < NAMED && p.def != current.def) {
        before.add(SchemaText.quote(p.name) + " (" + grouped(p.cost) + ")");
      }
    }
    return "the schema costs too much to load: " + grouped(cost) + " with " + SchemaText.quote(current.name) + ", at most "
        + grouped(BUDGET) + " (spec §14)" + (before.isEmpty() ? "" : ". The dearest so far: " + String.join(", ", before));
  }

  /** A number with {@code ,} between its thousands. */
  private static String grouped(long n) {
    return String.format(Locale.ROOT, "%,d", n);
  }

  /** Adds entries and pairs, or gives the failure, about what is at {@code pos} of file {@code unit}. */
  void add(long moreEntries, long morePairs, int unit, int pos) {
    long e = plus(entries, moreEntries);
    long p = plus(pairs, morePairs);
    long cost = plus(times(e, ENTRY), p);
    if (cost > BUDGET) {
      throw new SchemaSyntax.Fail(unit, pos, ErrorCode.SCHEMA_TOO_LARGE, tooLarge(cost));
    }
    long before = total();
    entries = e;
    pairs = p;
    meter.allow(total() - before);
  }

  /** The sum of two counts, saturating. */
  static long plus(long a, long b) {
    return Math.min(CAP, a + b);
  }

  /** The product of two counts, saturating. */
  static long times(long a, long b) {
    return a != 0 && b > CAP / a ? CAP : a * b;
  }
}
