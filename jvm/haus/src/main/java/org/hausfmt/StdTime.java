package org.hausfmt;

import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;

/**
 * The types of std/time (spec §13.2) and the strings each accepts: those its rule accepts, in the
 * rule language in the module's schema (spec/std/time.schema.haus), which the rule engine checks
 * as it checks every rule (spec/rules.md §9.6). Their types are built in (spec §15): a string the
 * rule rejects is {@code invalid-time}, not {@code rule-rejected}.
 *
 * <p>{@code Date} and {@code YearMonth} have one spelling per value and bind by default to {@link
 * java.time.LocalDate} and {@link java.time.YearMonth} (lossless, year {@code 0000} included). The
 * other six types have several spellings per value (fraction trailing zeros, {@code Z} vs {@code
 * +00:00}, syntactic zone names) and bind by default to the validating records nested here: {@link
 * Time}, {@link DateTime}, {@link Instant}, {@link ZonedDateTime}, {@link Duration} and {@link
 * TimeZone}. Lossy {@code java.time} types remain available as opt-in codecs (below) or explicit
 * record component types.
 */
public final class StdTime {
  private StdTime() {}

  /** The types of std/time, in the order its schema defines them. */
  public static final List<String> TYPES = StdModules.types("time");

  /**
   * A lossless {@code std/time#Time} value, validated on construction without normalizing.
   *
   * @param text the exact haus {@code Time} spelling, e.g. {@code 14:30:00.250}
   */
  public record Time(String text) {
    /** Validates {@code text} as an exact {@code std/time#Time}. */
    public Time {
      Objects.requireNonNull(text, "text");
      StdTime.check("Time", text);
    }

    /** The spelling itself. */
    @Override
    public String toString() {
      return text;
    }
  }

  /**
   * A lossless {@code std/time#DateTime} value, validated on construction without normalizing.
   *
   * @param text the exact haus {@code DateTime} spelling, e.g. {@code 2026-11-09T14:30:00.25}
   */
  public record DateTime(String text) {
    /** Validates {@code text} as an exact {@code std/time#DateTime}. */
    public DateTime {
      Objects.requireNonNull(text, "text");
      StdTime.check("DateTime", text);
    }

    /** The spelling itself. */
    @Override
    public String toString() {
      return text;
    }
  }

  /**
   * A lossless {@code std/time#Instant} value, validated on construction without normalizing.
   *
   * @param text the exact haus {@code Instant} spelling, e.g. {@code 2026-11-09T10:00:00.250+01:00}
   */
  public record Instant(String text) {
    /** Validates {@code text} as an exact {@code std/time#Instant}. */
    public Instant {
      Objects.requireNonNull(text, "text");
      StdTime.check("Instant", text);
    }

    /** The spelling itself. */
    @Override
    public String toString() {
      return text;
    }
  }

  /**
   * A lossless {@code std/time#ZonedDateTime} value, validated on construction without normalizing.
   *
   * @param text the exact haus {@code ZonedDateTime} spelling, e.g. {@code 2027-03-29T10:00:00+01:00[Europe/Lisbon]}
   */
  public record ZonedDateTime(String text) {
    /** Validates {@code text} as an exact {@code std/time#ZonedDateTime}. */
    public ZonedDateTime {
      Objects.requireNonNull(text, "text");
      StdTime.check("ZonedDateTime", text);
    }

    /** The spelling itself. */
    @Override
    public String toString() {
      return text;
    }
  }

  /**
   * A lossless {@code std/time#Duration} value, validated on construction without normalizing.
   *
   * @param text the exact haus {@code Duration} spelling, e.g. {@code PT30S} or {@code P1Y2M}
   */
  public record Duration(String text) {
    /** Validates {@code text} as an exact {@code std/time#Duration}. */
    public Duration {
      Objects.requireNonNull(text, "text");
      StdTime.check("Duration", text);
    }

    /** The spelling itself. */
    @Override
    public String toString() {
      return text;
    }
  }

  /**
   * A lossless {@code std/time#TimeZone} value, validated on construction without normalizing.
   *
   * @param text the exact haus {@code TimeZone} spelling, e.g. {@code Europe/Lisbon} or {@code -03:30}
   */
  public record TimeZone(String text) {
    /** Validates {@code text} as an exact {@code std/time#TimeZone}. */
    public TimeZone {
      Objects.requireNonNull(text, "text");
      StdTime.check("TimeZone", text);
    }

    /** The spelling itself. */
    @Override
    public String toString() {
      return text;
    }
  }

  // ── Opt-in lossy java.time codecs (spec §13.4) ──

  /** Opt-in lossy codec for {@code std/time#Time} as {@link LocalTime} (drops fraction trailing zeros). */
  public static final Codec<LocalTime> LOCAL_TIME = Codec.of(
      "std/time#Time",
      LocalTime.class,
      v -> LocalTime.parse(textOf(v)),
      t -> variantOf("Time", DateTimeFormatter.ISO_LOCAL_TIME.format(t)));

  /** Opt-in lossy codec for {@code std/time#DateTime} as {@link LocalDateTime} (drops fraction trailing zeros). */
  public static final Codec<LocalDateTime> LOCAL_DATE_TIME = Codec.of(
      "std/time#DateTime",
      LocalDateTime.class,
      v -> LocalDateTime.parse(textOf(v)),
      t -> variantOf("DateTime", DateTimeFormatter.ISO_LOCAL_DATE_TIME.format(t)));

  /** Opt-in lossy codec for {@code std/time#Instant} as {@link java.time.Instant} (drops offset and fraction spelling). */
  public static final Codec<java.time.Instant> JAVA_INSTANT = Codec.of(
      "std/time#Instant",
      java.time.Instant.class,
      v -> OffsetDateTime.parse(textOf(v)).toInstant(),
      t -> variantOf("Instant", t.toString()));

  /** Opt-in lossy codec for {@code std/time#Instant} as {@link OffsetDateTime} (merges {@code Z}/{@code +00:00} and fraction spelling). */
  public static final Codec<OffsetDateTime> OFFSET_DATE_TIME = Codec.of(
      "std/time#Instant",
      OffsetDateTime.class,
      v -> OffsetDateTime.parse(textOf(v)),
      t -> variantOf("Instant", DateTimeFormatter.ISO_OFFSET_DATE_TIME.format(t)));

  /** Opt-in lossy codec for {@code std/time#ZonedDateTime} as {@link java.time.ZonedDateTime} (rejects unknown zones; normalizes offset/fraction). */
  public static final Codec<java.time.ZonedDateTime> JAVA_ZONED_DATE_TIME = Codec.of(
      "std/time#ZonedDateTime",
      java.time.ZonedDateTime.class,
      v -> java.time.ZonedDateTime.parse(textOf(v)),
      t -> variantOf("ZonedDateTime", formatZonedDateTime(t)));

  /** Opt-in lossy codec for {@code std/time#Duration} as {@link java.time.Duration} (rejects Y/M/W; normalizes units and fraction). */
  public static final Codec<java.time.Duration> JAVA_DURATION = Codec.of(
      "std/time#Duration",
      java.time.Duration.class,
      v -> java.time.Duration.parse(textOf(v)),
      t -> variantOf("Duration", formatDuration(t)));

  /** Opt-in lossy codec for {@code std/time#TimeZone} as {@link ZoneId} (rejects zones unknown to the JDK). */
  public static final Codec<ZoneId> ZONE_ID = Codec.of(
      "std/time#TimeZone",
      ZoneId.class,
      v -> ZoneId.of(textOf(v)),
      t -> variantOf("TimeZone", t.getId()));

  private static String textOf(Value v) {
    return ((Value.Text) ((Value.Variant) v).get(0)).value();
  }

  private static Value variantOf(String tag, String text) {
    return new Value.Variant(tag, new Value[] {new Value.Text(text)});
  }

  /** Formats a {@link java.time.ZonedDateTime} with its {@code [zone]} suffix, including offset zones. */
  static String formatZonedDateTime(java.time.ZonedDateTime t) {
    if (t.getZone() instanceof ZoneOffset off) {
      String zone = off.equals(ZoneOffset.UTC) ? "+00:00" : off.getId();
      return DateTimeFormatter.ISO_OFFSET_DATE_TIME.format(t) + "[" + zone + "]";
    }
    return DateTimeFormatter.ISO_ZONED_DATE_TIME.format(t);
  }

  /** Formats a {@link java.time.Duration} with any leading sign before {@code P} (as std/time requires). */
  static String formatDuration(java.time.Duration d) {
    if (d.isNegative()) {
      return "-" + d.negated().toString();
    }
    return d.toString();
  }

  /** The rule of each type, compiled once from the module's schema. */
  private static final class Rules {
    static final Map<String, TypeRule> BY_TYPE = compile();

    private static Map<String, TypeRule> compile() {
      Schema module = Schema.parse(StdModules.text("time"));
      Map<String, TypeRule> out = new HashMap<>();
      for (String type : TYPES) {
        out.put(type, module.type(type).typ().inst.typeRule);
      }
      return Map.copyOf(out);
    }
  }

  /** Whether {@code name} is a type of std/time, such as {@code Date} or {@code Instant}. */
  public static boolean isType(String name) {
    return TYPES.contains(name);
  }

  /**
   * Checks that {@code text} is a valid value of the std/time type {@code type}, throwing a {@link
   * HausException} with the code {@link ErrorCode#INVALID_TIME} that says why if it isn't.
   *
   * @throws IllegalArgumentException if {@code type} is no type of std/time
   */
  public static void check(String type, String text) {
    if (!isType(type)) {
      throw new IllegalArgumentException(type + " is not a std/time type (it has " + String.join(", ", TYPES) + ")");
    }
    String reason = problem(new Value.Variant(type, new Value[] {new Value.Text(text)}), new long[1]);
    if (reason != null) {
      throw HausException.of(ErrorCode.INVALID_TIME, reason);
    }
  }

  /**
   * Null if {@code v}, a std/time type's tag around one string, is a valid value of that type,
   * else why not: the string, the type, and the message of its rule's failure (rules.md §9.3). The
   * steps of the rule are added to {@code meter[0]}.
   */
  static String problem(Value.Variant v, long[] meter) {
    String why = Rules.BY_TYPE.get(v.tag()).check(v, meter);
    if (why == null) {
      return null;
    }
    return Quoting.forMessage(((Value.Text) v.get(0)).value()) + " is not a " + v.tag() + ": " + why;
  }
}
