package org.hausfmt;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.DynamicTest.dynamicTest;

import java.util.List;
import java.util.stream.Stream;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

/**
 * The std/time types, checked by the rule engine with the rules of spec/std/time.schema.haus, on
 * the vectors of the Go and TypeScript tests, which cover every row of spec/std/time.md's table,
 * and the strings of the schema suite's std/time cases.
 */
class StdTimeTest {
  private static final String NINES = "9".repeat(400);

  private static final String[][] VALID = {
    {"Date", "2026-11-09"}, {"Date", "2024-02-29"}, {"Date", "2000-02-29"}, {"Date", "0000-01-01"},
    {"Date", "9999-12-31"}, {"Date", "2026-11-13"},
    {"Time", "00:00:00"}, {"Time", "23:59:59.999999999"}, {"Time", "14:30:00.250"},
    {"DateTime", "2026-11-09T14:30:00"}, {"DateTime", "2026-11-09T14:30:00.25"},
    {"Instant", "2026-11-09T14:30:00Z"}, {"Instant", "2026-11-09T14:30:00+01:00"},
    {"Instant", "2026-11-09T14:30:00.5-23:59"}, {"Instant", "2026-11-13T10:00:00.250+01:00"},
    {"Instant", "2026-11-13T10:00:00+00:00"},
    {"ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon]"},
    {"ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Atlantis]"},
    {"ZonedDateTime", "2027-03-29T10:00:00+05:00[Europe/Lisbon]"},
    {"ZonedDateTime", "2026-11-09T14:30:00Z[+01:00]"},
    {"ZonedDateTime", "2026-11-09T14:30:00-05:00[America/Port-au-Prince]"},
    {"ZonedDateTime", "2026-11-09T14:30:00Z[America/Argentina/Buenos_Aires]"},
    {"Duration", "PT30S"}, {"Duration", "P1Y2M3W4DT5H6M7.5S"}, {"Duration", "-PT1H"}, {"Duration", "PT0S"},
    {"Duration", "PT0.000S"}, {"Duration", "P1DT0.5S"}, {"Duration", "PT0.5S"}, {"Duration", "PT0.05S"},
    {"Duration", "-PT0.001S"}, {"Duration", "-P10D"}, {"Duration", "-P1DT12H"}, {"Duration", "PT1.50S"},
    {"Duration", "P4294967295Y"}, {"Duration", "P4294967295M"}, {"Duration", "P4294967295W"},
    {"Duration", "PT9007199254740991S"}, {"Duration", "P104249991374D"},
    {"Duration", "PT2501999792983H"}, {"Duration", "PT150119987579016M"},
    {"Duration", "P104249991374DT0.999999999S"}, {"Duration", "P104249991374DT27391S"},
    {"YearMonth", "2026-11"}, {"YearMonth", "0000-01"},
    {"TimeZone", "Europe/Lisbon"}, {"TimeZone", "UTC"}, {"TimeZone", "Etc/GMT+1"}, {"TimeZone", "-03:30"},
    {"TimeZone", "Europe/Z"}, {"TimeZone", "a/..."}, {"TimeZone", "x.y/_z"}, {"TimeZone", "a".repeat(255)},
  };

  private static final String[][] INVALID = {
    {"Date", "2026-02-30"},
    {"Date", "2026-02-29"},
    {"Date", "1900-02-29"},
    {"Date", "2026-04-31"},
    {"Date", "2026-13-01"},
    {"Date", "2026-00-10"},
    {"Date", "20261109"},
    {"Date", "+12026-11-09"},
    {"Date", "-0001-01-01"},
    {"Date", "2026-W45-1"},
    {"Date", "2026-313"},
    {"Date", "2026-11-13T10:00:00Z"},
    {"Time", "14:30"},
    {"Time", "24:00:00"},
    {"Time", "25:00:00"},
    {"Time", "23:59:60"},
    {"Time", "23:59:61"},
    {"Time", "12:60:00"},
    {"Time", "12:00:00.1234567890"},
    {"Time", "12:00:00."},
    {"DateTime", "2026-11-09t14:30:00"},
    {"DateTime", "2026-11-09 14:30:00"},
    {"DateTime", "2026-11-09T14:30:00Z"},
    {"Instant", "2026-11-09T14:30:00"},
    {"Instant", "2026-11-13T10:00:00"},
    {"Instant", "2026-11-09T14:30:00z"},
    {"Instant", "2026-11-09T14:30:00+0100"},
    {"Instant", "2026-11-09T14:30:00-00:00"},
    {"Instant", "2026-11-09T14:30:00+24:00"},
    {"Instant", "2026-11-09T14:30:00+01:60"},
    {"Instant", "2016-12-31T23:59:60Z"},
    {"ZonedDateTime", "2027-03-29T10:00:00[Europe/Lisbon]"},
    {"ZonedDateTime", "2027-03-29T10:00:00+01:00"},
    {"ZonedDateTime", "2027-03-29T10:00:00+01:00[!Europe/Lisbon]"},
    {"ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]"},
    {"ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/../etc]"},
    {"ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe//Lisbon]"},
    {"ZonedDateTime", "2027-03-29T10:00:00+01:00[-00:00]"},
    {"ZonedDateTime", "2027-02-29T10:00:00+01:00[!]"},
    {"Duration", "P"},
    {"Duration", "PT"},
    {"Duration", "P1DT"},
    {"Duration", "+PT1H"},
    {"Duration", "PT1.5H"},
    {"Duration", "PT1.S"},
    {"Duration", "PT1.1234567890S"},
    {"Duration", "p1d"},
    {"Duration", "P1D2Y"},
    {"Duration", "P4294967296Y"},
    {"Duration", "P4294967296W"},
    {"Duration", "P104249991375D"},
    {"Duration", "PT9007199254740992S"},
    {"Duration", "P104249991374DT27392S"},
    {"Duration", "P" + NINES + "Y"},
    {"Duration", "PT" + NINES + "S"},
    {"Duration", "P" + NINES + "D"},
    {"Duration", "P01D"},
    {"Duration", "PT00S"},
    {"Duration", "PT01.5S"},
    {"Duration", "-P0D"},
    {"Duration", "-PT0S"},
    {"Duration", "-PT0.000S"},
    {"Duration", "-P0Y0M"},
    {"Duration", "P0D"},
    {"Duration", "P1DT0S"},
    {"Duration", "P0Y1D"},
    {"Duration", "PT1H0M"},
    {"Duration", "PT1M0.0S"},
    {"Duration", "P1DT0.00S"},
    {"Duration", "P1Y0W"},
    {"Duration", "PT0H1S"},
    {"Duration", "PT0M0S"},
    {"YearMonth", "2026-13"},
    {"YearMonth", "2026-00"},
    {"YearMonth", "2026-1"},
    {"TimeZone", "europe lisbon"},
    {"TimeZone", "/Lisbon"},
    {"TimeZone", "Europe/"},
    {"TimeZone", "1abc"},
    {"TimeZone", ""},
    {"TimeZone", "a".repeat(256)},
    {"TimeZone", "Europe//Lisbon"},
    {"TimeZone", "Europe/./Lisbon"},
    {"TimeZone", "+24:00"},
    // Z is the offset letter, not a zone name.
    {"TimeZone", "Z"},
    {"ZonedDateTime", "2027-03-29T10:00:00Z[Z]"},
    {"ZonedDateTime", "2027-03-29T10:00:00+00:00[Z]"},
    // Only ASCII: a digit or letter of another script is not one of the grammar.
    {"Date", "２026-11-09"}, // a fullwidth 2
    {"Date", "2026-11-0٩"}, // an Arabic-Indic 9
    {"Time", "14:30:00.٥"},
    {"Duration", "P١D"},
    {"TimeZone", "Europe/Lisbön"},
    {"TimeZone", "Éurope/Lisbon"},
    {"TimeZone", "Europe/😀"},
    // Lone surrogates, which no UTF-8 text holds, are characters outside the grammar too.
    {"TimeZone", "Europe/\uD800"},
    {"Date", "2026-11-0\uDC00"},
    {"Duration", "PT1\uD800S"},
    {"ZonedDateTime", "2027-03-29T10:00:00+01:00[\uDFFF]"},
  };

  /** Null if {@code text} is a valid value of {@code type}, else the reason of its {@code invalid-time}. */
  private static String problem(String type, String text) {
    try {
      StdTime.check(type, text);
      return null;
    } catch (HausException e) {
      assertEquals(ErrorCode.INVALID_TIME, e.code(), e.getMessage());
      return e.reason();
    }
  }

  @TestFactory
  Stream<DynamicTest> valid() {
    return Stream.of(VALID).map(c -> dynamicTest(c[0] + " " + c[1], () -> assertNull(problem(c[0], c[1]))));
  }

  @TestFactory
  Stream<DynamicTest> invalid() {
    return Stream.of(INVALID).map(c -> dynamicTest(c[0] + " " + c[1], () -> {
      String reason = problem(c[0], c[1]);
      assertTrue(reason != null && reason.contains(" is not a " + c[0] + ": "), () -> "got " + reason);
    }));
  }

  /** The message: the text, the type, and the message of the failing condition of the type's rule. */
  @Test
  void messages() {
    assertEquals("\"2026-02-30\" is not a Date: the month has no such day", problem("Date", "2026-02-30"));
    assertEquals("\"14:30\" is not a Time: not a time hh:mm:ss[.f] (hour 00-23, no leap second)", problem("Time", "14:30"));
    assertEquals("\"P1DT\" is not a Duration: T is followed by hours, minutes or seconds", problem("Duration", "P1DT"));
    assertEquals("\"Z\" is not a TimeZone: Z is the offset letter, not a zone name", problem("TimeZone", "Z"));
    IllegalArgumentException e = assertThrows(IllegalArgumentException.class, () -> StdTime.check("Clock", "12:00:00"));
    assertTrue(e.getMessage().contains("Clock is not a std/time type"), e.getMessage());
  }

  @Test
  void types() {
    assertEquals(
        List.of("Date", "Time", "DateTime", "Instant", "ZonedDateTime", "Duration", "YearMonth", "TimeZone"),
        StdTime.TYPES);
    for (String type : StdTime.TYPES) {
      assertTrue(StdTime.isType(type));
    }
    assertFalse(StdTime.isType("Clock"));
    assertFalse(StdTime.isType("date"));
  }

  /** Long texts are read in one pass (rules.md §9.6): a million digits or characters take no time to reject. */
  @Test
  void longTexts() {
    String million = "9".repeat(1_000_000);
    assertTrue(problem("Duration", "P" + million + "Y") != null);
    assertTrue(problem("Duration", "PT" + million + "S") != null);
    assertTrue(problem("Duration", "P" + "0".repeat(1_000_000) + "D") != null);
    assertTrue(problem("TimeZone", "a/".repeat(500_000) + "b") != null);
    assertTrue(problem("ZonedDateTime", "2027-03-29T10:00:00+01:00[" + "[".repeat(1_000_000)) != null);
    assertNull(problem("Duration", "PT1." + "0".repeat(8) + "1S"));
  }

  @Test
  void recordWrappersValidateStrictly() {
    assertEquals("14:30:00.250", new StdTime.Time("14:30:00.250").toString());
    assertEquals("2026-11-09T14:30:00.25", new StdTime.DateTime("2026-11-09T14:30:00.25").toString());
    assertEquals("2026-11-09T10:00:00+00:00", new StdTime.Instant("2026-11-09T10:00:00+00:00").toString());
    assertEquals("2027-03-29T10:00:00+01:00[Europe/Atlantis]",
        new StdTime.ZonedDateTime("2027-03-29T10:00:00+01:00[Europe/Atlantis]").toString());
    assertEquals("PT0.000S", new StdTime.Duration("PT0.000S").toString());
    assertEquals("Foo/Bar", new StdTime.TimeZone("Foo/Bar").toString());

    // Distinct spellings are distinct values under haus equality.
    assertFalse(new StdTime.Instant("2026-11-09T10:00:00Z").equals(new StdTime.Instant("2026-11-09T10:00:00+00:00")));
    assertFalse(new StdTime.Time("14:30:00.250").equals(new StdTime.Time("14:30:00.25")));
    assertFalse(new StdTime.Duration("PT0S").equals(new StdTime.Duration("PT0.000S")));

    // Invalid spellings throw INVALID_TIME; null throws NullPointerException.
    assertEquals(ErrorCode.INVALID_TIME, assertThrows(HausException.class, () -> new StdTime.Time("14:30")).code());
    assertEquals(ErrorCode.INVALID_TIME, assertThrows(HausException.class, () -> new StdTime.DateTime("2026-11-09 14:30:00")).code());
    assertEquals(ErrorCode.INVALID_TIME, assertThrows(HausException.class, () -> new StdTime.Instant("2026-11-09T14:30:00z")).code());
    assertEquals(ErrorCode.INVALID_TIME, assertThrows(HausException.class, () -> new StdTime.ZonedDateTime("2027-03-29T10:00:00+01:00")).code());
    assertEquals(ErrorCode.INVALID_TIME, assertThrows(HausException.class, () -> new StdTime.Duration("PT1.5H")).code());
    assertEquals(ErrorCode.INVALID_TIME, assertThrows(HausException.class, () -> new StdTime.TimeZone("Z")).code());
    assertThrows(NullPointerException.class, () -> new StdTime.Instant(null));
  }
}
