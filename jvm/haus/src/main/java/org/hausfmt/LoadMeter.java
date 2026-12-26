package org.hausfmt;

/**
 * A meter of the work of loading a schema (spec §14, "A meter for loading"): the steps are counted
 * as they are taken, a turn of a loop each, or an operation on a row of a pattern's states
 * (spec/rules.md §9.6). No schema takes more than its text and its load cost allow, unless loading
 * does work that nothing counts: a mistake, found before it takes all the time or memory there is.
 */
final class LoadMeter {
  /**
   * The steps for each character of the files and each unit of the cost: over four times the most
   * measured, 1.9, of patterns of one position that reads a set of 9,000 runs.
   */
  static final long STEPS = 8;

  /** The steps a load may take beyond those. */
  private static final long MORE = 1 << 16;

  private final long each;
  private long left = MORE;
  private int unit;
  private int pos;

  LoadMeter(long each) {
    this.each = each;
  }

  /** Allows the steps for {@code n} more characters, or units of the cost. */
  void allow(long n) {
    left += each * n;
  }

  /** What is loaded now is at {@code pos} of file {@code unit}: a failure is reported there. */
  void at(int unit, int pos) {
    this.unit = unit;
    this.pos = pos;
  }

  /** Counts {@code n} steps, before they are taken. */
  void step(long n) {
    left -= n;
    if (left < 0) {
      throw new SchemaSyntax.Fail(unit, pos, ErrorCode.STEP_BUDGET,
          "loading takes more steps than any schema needs (spec §14): a mistake in this library, please report it");
    }
  }
}
