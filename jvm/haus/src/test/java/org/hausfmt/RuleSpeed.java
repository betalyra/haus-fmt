package org.hausfmt;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * A short benchmark, not a test: the cost of checking one value of each std/time type with its
 * rule (test-suite/rules/schemas/std-time.schema.haus, through the rule engine) against the
 * hand-written checker of {@link StdTime}, which the switch-over replaces. Run with the test
 * classes on the class path: {@code RuleSpeed REPO-ROOT [SECONDS-PER-ROUND]}.
 */
public final class RuleSpeed {
  private RuleSpeed() {}

  private static final Map<String, String[]> SAMPLES = new LinkedHashMap<>();

  static {
    SAMPLES.put("Date", new String[] {"2026-11-09", "2024-02-29", "0000-02-29", "1999-12-31"});
    SAMPLES.put("Time", new String[] {"14:30:00.250", "23:59:59.999999999", "00:00:00", "12:00:01"});
    SAMPLES.put("DateTime", new String[] {"2026-11-09T14:30:00", "2026-11-09T14:30:00.123", "1970-01-01T00:00:00"});
    SAMPLES.put("Instant", new String[] {"2026-11-09T14:30:00Z", "2026-11-09T14:30:00.5-23:59",
        "2026-11-09T13:30:00+00:00"});
    SAMPLES.put("ZonedDateTime", new String[] {"2027-03-29T10:00:00+01:00[Europe/Lisbon]",
        "2026-11-09T14:30:00Z[+01:00]", "2026-11-09T14:30:00Z[America/Argentina/Buenos_Aires]"});
    SAMPLES.put("Duration", new String[] {"PT1H30M", "P1Y2M3W4DT5H6M7.5S", "PT0S", "-PT0.001S"});
    SAMPLES.put("YearMonth", new String[] {"2026-11", "0000-01"});
    SAMPLES.put("TimeZone", new String[] {"Europe/Lisbon", "+01:00", "Etc/GMT+1"});
  }

  private static volatile Object sink;

  public static void main(String[] args) throws Exception {
    Path root = Path.of(args.length > 0 ? args[0] : ".");
    double seconds = args.length > 1 ? Double.parseDouble(args[1]) : 0.5;
    List<String> only = args.length > 2 ? List.of(args[2].split(",")) : null;
    Schema schema = Schema.parse(Files.readString(root.resolve("test-suite/rules/schemas/std-time.schema.haus")));
    System.out.printf("%-14s %12s %12s %8s%n", "type", "hand ns/op", "rules ns/op", "ratio");
    List<Double> ratios = new ArrayList<>();
    for (Map.Entry<String, String[]> e : SAMPLES.entrySet()) {
      String type = e.getKey();
      if (only != null && !only.contains(type)) {
        continue;
      }
      String[] texts = e.getValue();
      TypeRule rule = schema.type(type).typ().inst.typeRule;
      Value[] values = new Value[texts.length];
      for (int i = 0; i < texts.length; i++) {
        values[i] = Value.variant(type, Value.string(texts[i]));
        if (rule.check(values[i]) != null || StdTime.problem(type, texts[i]) != null) {
          throw new AssertionError(type + " " + texts[i] + " should be valid");
        }
      }
      double hand = measure(seconds, () -> {
        Object last = null;
        for (String t : texts) {
          last = StdTime.problem(type, t);
        }
        return last;
      }) / texts.length;
      double rules = measure(seconds, () -> {
        Object last = null;
        for (Value v : values) {
          last = rule.check(v);
        }
        return last;
      }) / texts.length;
      ratios.add(rules / hand);
      System.out.printf("%-14s %12.1f %12.1f %8.2f%n", type, hand, rules, rules / hand);
    }
    double geo = Math.exp(ratios.stream().mapToDouble(Math::log).average().orElse(0));
    System.out.printf("geometric mean of the ratios: %.2f%n", geo);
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
