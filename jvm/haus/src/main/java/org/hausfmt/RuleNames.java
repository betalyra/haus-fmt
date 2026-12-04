package org.hausfmt;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.function.Consumer;
import org.hausfmt.RuleAst.Binder;
import org.hausfmt.RuleAst.Clause;
import org.hausfmt.RuleAst.Cond;
import org.hausfmt.RuleAst.Def;
import org.hausfmt.RuleAst.Pat;
import org.hausfmt.RuleAst.Sub;
import org.hausfmt.SchemaSyntax.Fail;

/**
 * The last syntax check of a schema file's rules, once the whole file is read (spec/rules.md
 * §3.1): a capture, parameter or binder name that is the name of a character set, named pattern
 * or function defined anywhere in the file is {@code schema-syntax}.
 */
final class RuleNames {
  private RuleNames() {}

  private record Use(int pos, String name, String what) {}

  static void check(SchemaSyntax.File f) {
    Set<String> defined = new HashSet<>();
    for (Def d : f.ruleDefs) {
      defined.add(d.name());
    }
    if (defined.isEmpty()) {
      return;
    }
    List<Use> uses = new ArrayList<>();
    for (Object o : f.order) {
      if (o instanceof RuleAst.FnDef fn) {
        for (int i = 0; i < fn.params().size(); i++) {
          uses.add(new Use(fn.paramPos().get(i), fn.params().get(i), "a parameter"));
        }
      } else if (o instanceof RuleAst.PatDef pd) {
        captures(pd.body(), uses::add);
        conds(pd.conds(), uses::add);
      } else if (o instanceof SchemaSyntax.TypeDef td && td.rule != null) {
        for (Clause c : td.rule.clauses()) {
          if (c.isTag()) {
            captures(c.tagPat(), uses::add);
          } else {
            binderNames(c.binder(), uses::add);
            conds(c.conds(), uses::add);
          }
        }
      }
    }
    Use first = null;
    for (Use u : uses) {
      if (defined.contains(u.name) && (first == null || u.pos < first.pos)) {
        first = u;
      }
    }
    if (first != null) {
      throw new Fail(first.pos, ErrorCode.SCHEMA_SYNTAX, first.what + " can't be named " + first.name
          + ", the name of a character set, pattern or function of the file");
    }
  }

  private static void conds(List<Cond> conds, Consumer<Use> out) {
    for (Cond c : conds) {
      if (c.isMatch()) {
        captures(c.pat(), out);
      }
    }
  }

  private static void captures(Pat p, Consumer<Use> out) {
    RuleWalk.eachPat(p, x -> {
      if (x instanceof RuleAst.Cap cap) {
        out.accept(new Use(cap.pos(), cap.name(), "a capture"));
      }
    });
  }

  private static void binderNames(Binder b, Consumer<Use> out) {
    List<Binder> stack = new ArrayList<>();
    stack.add(b);
    while (!stack.isEmpty()) {
      Binder x = stack.remove(stack.size() - 1);
      if (x.subs() == null) {
        continue;
      }
      for (Sub s : x.subs()) {
        if (s.nested() != null) {
          stack.add(s.nested());
        } else if (!s.skip()) {
          out.accept(new Use(s.pos(), s.name(), "a binder's name"));
        }
      }
    }
  }
}
