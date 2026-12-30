package org.hausfmt;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

/**
 * The compile report (test-suite/rules/formats.md, Appendix B): what a schema costs to load and its rules to check,
 * for comparing two implementations. It reads the numbers off the load: nothing is counted again.
 */
final class CompileReport {
  private final String cost;
  /** Per type of the schema's files, but those of the standard modules: its entries. */
  private final Map<String, Long> types = new TreeMap<>();
  private final Map<String, RuleCheck.Certificate> rules;

  CompileReport(LoadCost cost, SchemaGraph graph, Map<String, RuleCheck.Certificate> rules) {
    this.cost = "cost " + cost.total() + " " + cost.entries() + " " + cost.pairs();
    this.rules = rules;
    for (SchemaGraph.Def d : graph.defs) {
      if (!d.standard) {
        types.put(d.id, d.size);
      }
    }
  }

  /** Its lines, sorted. */
  List<String> lines() {
    List<String> out = new ArrayList<>(List.of(cost));
    types.forEach((id, entries) -> {
      RuleCheck.Certificate c = rules.get(id);
      out.add("type " + id + " " + entries + " " + (c == null ? 0 : c.operations));
    });
    rules.forEach((id, c) -> {
      if (c.tagSteps >= 0) {
        out.add("argument " + id + " - - " + c.tagSteps);
      }
      for (RuleSteps.Argument a : c.arguments) {
        StringBuilder path = new StringBuilder("$");
        a.path().forEach(i -> path.append('[').append(i).append(']'));
        out.add("argument " + id + " " + a.tag + " " + path + " " + a.steps);
      }
      for (int k = 0; k < c.uses.size(); k++) {
        RuleCheck.Use u = c.uses.get(k);
        out.add("use " + id + " " + k + " " + u.facts().nodes() + " " + u.facts().positions() + " " + u.facts().runs() + " "
            + u.width());
      }
    });
    out.sort(null);
    return out;
  }
}
