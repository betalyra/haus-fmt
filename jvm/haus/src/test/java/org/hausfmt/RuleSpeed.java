package org.hausfmt;

import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * A short benchmark, not a test: the cost of checking one value of each std/time type with its
 * rule, through the rule engine, on valid and on invalid strings. Its rules are those of the
 * built-in std/time (spec/std/time.schema.haus). Run with the test classes on the class path:
 * {@code RuleSpeed [SECONDS-PER-ROUND [TYPE,…]]}; one type per run gives the steadiest numbers.
 */
public final class RuleSpeed {
  private RuleSpeed() {}

  private static final Map<String, String[]> VALID = new LinkedHashMap<>();
  private static final Map<String, String[]> INVALID = new LinkedHashMap<>();

  static {
    VALID.put("Date", new String[] {"2026-11-09", "2024-02-29", "0000-02-29", "1999-12-31"});
    VALID.put("Time", new String[] {"14:30:00.250", "23:59:59.999999999", "00:00:00", "12:00:01"});
    VALID.put("DateTime", new String[] {"2026-11-09T14:30:00", "2026-11-09T14:30:00.123", "1970-01-01T00:00:00"});
    VALID.put("Instant", new String[] {"2026-11-09T14:30:00Z", "2026-11-09T14:30:00.5-23:59",
        "2026-11-09T13:30:00+00:00"});
    VALID.put("ZonedDateTime", new String[] {"2027-03-29T10:00:00+01:00[Europe/Lisbon]",
        "2026-11-09T14:30:00Z[+01:00]", "2026-11-09T14:30:00Z[America/Argentina/Buenos_Aires]"});
    VALID.put("Duration", new String[] {"PT1H30M", "P1Y2M3W4DT5H6M7.5S", "PT0S", "-PT0.001S"});
    VALID.put("YearMonth", new String[] {"2026-11", "0000-01"});
    VALID.put("TimeZone", new String[] {"Europe/Lisbon", "+01:00", "Etc/GMT+1"});

    INVALID.put("Date", new String[] {"2026-02-29", "1900-02-29", "2026-13-01", "20261109"});
    INVALID.put("Time", new String[] {"24:00:00", "23:59:60", "14:30", "14:30:00.1234567890"});
    INVALID.put("DateTime", new String[] {"2026-11-09t14:30:00", "2026-11-09T14:30:00Z", "2026-02-30T00:00:00"});
    INVALID.put("Instant", new String[] {"2026-11-09T14:30:00-00:00", "2026-11-09T14:30:00",
        "2026-11-09T14:30:00+24:00"});
    INVALID.put("ZonedDateTime", new String[] {"2024-01-01T00:00:00Z[Z]", "2027-03-29T10:00:00+01:00[Europe/../etc]",
        "2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]"});
    INVALID.put("Duration", new String[] {"P", "PT", "P01D", "P1DT0S", "-PT0S", "P104249991375D"});
    INVALID.put("YearMonth", new String[] {"2026-13", "2026-11-01"});
    INVALID.put("TimeZone", new String[] {"Z", "-00:00", "Europe//Lisbon"});
  }

  private static volatile Object sink;

  public static void main(String[] args) {
    double seconds = args.length > 0 ? Double.parseDouble(args[0]) : 0.5;
    List<String> only = args.length > 1 ? List.of(args[1].split(",")) : StdTime.TYPES;
    Schema schema = Schema.parse(StdModules.text("time"));
    System.out.printf("%-14s %12s %12s%n", "type", "valid ns/op", "invalid ns/op");
    for (String type : only) {
      TypeRule rule = schema.type(type).typ().inst.typeRule;
      double valid = perCheck(rule, type, VALID.get(type), false, seconds);
      double invalid = perCheck(rule, type, INVALID.get(type), true, seconds);
      System.out.printf("%-14s %12.1f %12.1f%n", type, valid, invalid);
    }
  }

  /** The median time of one check of one of {@code texts}, in ns, each of which is invalid if {@code bad}. */
  private static double perCheck(TypeRule rule, String type, String[] texts, boolean bad, double seconds) {
    Value[] values = new Value[texts.length];
    for (int i = 0; i < texts.length; i++) {
      values[i] = Value.variant(type, Value.string(texts[i]));
      if ((rule.check(values[i]) != null) != bad) {
        throw new AssertionError(type + " " + texts[i] + " should be " + (bad ? "invalid" : "valid"));
      }
    }
    return measure(seconds, () -> {
      Object last = null;
      for (Value v : values) {
        last = rule.check(v);
      }
      return last;
    }) / texts.length;
  }

  /** The median time of one call of {@code body}, in ns, over rounds after a warm-up. */
  private static double measure(double seconds, java.util.function.Supplier<Object> body) {
    long budget = (long) (seconds * 1e9);
    for (int w = 0; w < 3; w++) {
      long end = System.nanoTime() + budget;
      while (System.nanoTime() < end) {
        for (int i = 0; i < 1000; i++) {
          sink = body.get();
        }
      }
    }
    double[] rounds = new double[5];
    for (int r = 0; r < rounds.length; r++) {
      long calls = 0;
      long start = System.nanoTime();
      long end = start + budget;
      long now;
      do {
        for (int i = 0; i < 1000; i++) {
          sink = body.get();
        }
        calls += 1000;
        now = System.nanoTime();
      } while (now < end);
      rounds[r] = (double) (now - start) / calls;
    }
    Arrays.sort(rounds);
    return rounds[rounds.length / 2];
  }
}
