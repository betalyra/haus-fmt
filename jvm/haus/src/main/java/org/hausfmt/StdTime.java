package org.hausfmt;

import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * The types of std/time (spec §13.2) and the strings each accepts: those its rule accepts, in the
 * rule language in the module's schema (spec/std/time.schema.haus), which the rule engine checks
 * as it checks every rule (spec/rules.md §9.6). Their types are built in (spec §15): a string the
 * rule rejects is {@code invalid-time}, not {@code rule-rejected}.
 */
public final class StdTime {
  private StdTime() {}

  /** The types of std/time, in the order its schema defines them. */
  public static final List<String> TYPES = StdModules.types("time");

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
    String reason = problem(new Value.Variant(type, new Value[] {new Value.Text(text)}));
    if (reason != null) {
      throw HausException.of(ErrorCode.INVALID_TIME, reason);
    }
  }

  /**
   * Null if {@code v}, a std/time type's tag around one string, is a valid value of that type,
   * else why not: the string, the type, and the message of its rule's failure (rules.md §9.3).
   */
  static String problem(Value.Variant v) {
    String why = Rules.BY_TYPE.get(v.tag()).check(v);
    if (why == null) {
      return null;
    }
    return Quoting.forMessage(((Value.Text) v.get(0)).value()) + " is not a " + v.tag() + ": " + why;
  }
}
