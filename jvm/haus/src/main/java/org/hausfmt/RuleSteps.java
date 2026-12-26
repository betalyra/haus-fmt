package org.hausfmt;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.LinkedList;
import java.util.List;
import java.util.Map;
import org.hausfmt.SchemaSyntax.Fail;
import org.hausfmt.SchemaTypes.Instance;

/**
 * The steps that rules take for each character of an argument (spec/rules.md §7.5), over every
 * clause that reads it: that of its own type, and those of the types around it, whose nested binders
 * reach it. They are summed when every rule of the schema is loaded, as a type may be loaded after
 * one that looks into it.
 */
final class RuleSteps {
  /** The most steps for each character of an argument or a tag. */
  static final int MAX = 64;

  /** How a nested binder reaches the value it is for: argument {@code index} of the one at {@code from}, null for the whole. */
  record Reach(Reach from, int index, Instance type) {}

  /** An argument on which a clause takes steps of its own: {@code index} of the value at {@code at}. */
  static final class Argument {
    final String tag;
    private final Reach at;
    private final int index;
    /** The steps: those of the clause itself, then with those of the types inside. */
    long steps;

    Argument(String tag, Reach at, int index, long steps) {
      this.tag = tag;
      this.at = at;
      this.index = index;
      this.steps = steps;
    }

    /** Its place from the value: the indexes on the way. */
    List<Integer> path() {
      LinkedList<Integer> path = new LinkedList<>(List.of(index));
      for (Reach r = at; r != null; r = r.from) {
        path.addFirst(r.index);
      }
      return path;
    }
  }

  private record Clause(int unit, int pos, List<Argument> arguments) {}

  private final List<Clause> clauses = new ArrayList<>();
  /** Per type with one case, the steps of its clause by the place of the argument. */
  private final Map<Instance, Map<List<Integer>, Long>> own = new HashMap<>();

  /** Adds what a clause of {@code type}, at {@code pos} of file {@code unit}, takes by itself. */
  void add(Instance type, int unit, int pos, List<Argument> arguments) {
    clauses.add(new Clause(unit, pos, arguments));
    if (type.body.vrt.cases.length == 1) {
      Map<List<Integer>, Long> steps = own.computeIfAbsent(type, t -> new HashMap<>());
      arguments.forEach(a -> steps.put(a.path(), a.steps));
    }
  }

  /** Sums every clause's steps with those of the types inside; one that takes too many together is {@code rule-too-large}. */
  void sum(LoadMeter meter) {
    for (Clause c : clauses) {
      meter.at(c.unit, c.pos);
      for (Argument a : c.arguments) {
        LinkedList<Integer> inside = new LinkedList<>(List.of(a.index));
        for (Reach r = a.at; r != null; r = r.from) {
          meter.step(1);
          a.steps += own.getOrDefault(r.type, Map.of()).getOrDefault(inside, 0L);
          inside.addFirst(r.index);
        }
        if (a.steps > MAX) {
          throw new Fail(c.unit, c.pos, ErrorCode.RULE_TOO_LARGE, "the clause of " + SchemaText.quote(a.tag)
              + " and those of the types inside take " + a.steps + " steps for each character of an argument, at most " + MAX
              + " (rules.md §7.5)");
        }
      }
    }
  }
}
