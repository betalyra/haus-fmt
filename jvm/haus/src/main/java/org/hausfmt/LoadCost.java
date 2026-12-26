package org.hausfmt;

/**
 * What a schema costs to load (spec §14, "The load cost"): its entries, and the pairs of positions
 * of its patterns. Each part is added before the work it stands for, and refused, before that work,
 * when it would bring the cost over the budget. Counts saturate, far beyond the budget.
 */
final class LoadCost {
  /** The most a schema may cost to load. */
  static final long BUDGET = 1L << 24;

  /** What one entry costs. */
  private static final long ENTRY = 32;

  /** Counts saturate here (spec/rules.md §7.1). */
  private static final long CAP = 1L << 40;

  /** Allows steps for what is paid. */
  private final LoadMeter meter;
  private long entries;
  private long pairs;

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

  /** Adds entries and pairs, or gives the failure, about what is at {@code pos} of file {@code unit}. */
  void add(long moreEntries, long morePairs, int unit, int pos) {
    long e = plus(entries, moreEntries);
    long p = plus(pairs, morePairs);
    if (plus(times(e, ENTRY), p) > BUDGET) {
      throw new SchemaSyntax.Fail(unit, pos, ErrorCode.SCHEMA_TOO_LARGE, "the schema costs more to load than the "
          + BUDGET + " a schema may (spec §14, \"The load cost\")");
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
