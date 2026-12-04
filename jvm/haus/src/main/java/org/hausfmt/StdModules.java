package org.hausfmt;

import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;

/**
 * The standard modules (spec §13.2), built in: {@code std/time} and {@code std/uuid}. Their texts
 * are the files of spec/std/ at the version this library ships, resources of this class, and
 * their types' rules are written in them in the rule language, which the rule engine checks like
 * any other (spec/rules.md §9.6).
 */
final class StdModules {
  private StdModules() {}

  /** The standard modules' names, as imports write them after {@code std/}. */
  static final List<String> NAMES = List.of("time", "uuid");

  /** Each module's text and the names of its types, read once. */
  private static final class Texts {
    static final Map<String, String> TEXT = Map.of("time", read("time"), "uuid", read("uuid"));
    static final Map<String, List<String>> TYPES = Map.of("time", types("time"), "uuid", types("uuid"));

    private static String read(String module) {
      String path = "std/" + module + ".schema.haus";
      try (InputStream in = StdModules.class.getResourceAsStream(path)) {
        if (in == null) {
          throw new IllegalStateException("the standard module std/" + module + " is missing from this library: " + path);
        }
        return new String(in.readAllBytes(), StandardCharsets.UTF_8);
      } catch (IOException e) {
        throw new UncheckedIOException(e);
      }
    }

    private static List<String> types(String module) {
      return SchemaSyntax.parseFile(TEXT.get(module)).types.stream().map(d -> d.name).toList();
    }
  }

  /** Whether {@code module} ({@code time}) is a standard module. */
  static boolean exists(String module) {
    return NAMES.contains(module);
  }

  /** The schema text of the standard module {@code module} ({@code time}). */
  static String text(String module) {
    return Texts.TEXT.get(module);
  }

  /** The names of the types of the standard module {@code module}, in the order its text defines them. */
  static List<String> types(String module) {
    return Texts.TYPES.get(module);
  }

  /** The standard module that has a type called {@code name}, or null. */
  static String moduleOf(String name) {
    for (String m : NAMES) {
      if (types(m).contains(name)) {
        return m;
      }
    }
    return null;
  }
}
