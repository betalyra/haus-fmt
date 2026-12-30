package org.hausfmt;

import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.hausfmt.RuleAst.Binder;
import org.hausfmt.RuleAst.Clause;
import org.hausfmt.RuleAst.Cond;
import org.hausfmt.RuleAst.Expr;
import org.hausfmt.RuleAst.Op;
import org.hausfmt.RuleAst.PatNode;
import org.hausfmt.RuleAst.Sub;
import org.hausfmt.RuleKinds.Kind;
import org.hausfmt.RuleKinds.Name;
import org.hausfmt.RulePatterns.Checked;
import org.hausfmt.RulePatterns.Expanded;
import org.hausfmt.RulePatterns.Mark;
import org.hausfmt.RulePatterns.Named;
import org.hausfmt.RulePatterns.Range;
import org.hausfmt.RuleProgram.Val;
import org.hausfmt.RuleSteps.Reach;
import org.hausfmt.SchemaSyntax.Fail;
import org.hausfmt.SchemaSyntax.TypeDef;
import org.hausfmt.SchemaTypes.CaseType;
import org.hausfmt.SchemaTypes.Instance;
import org.hausfmt.SchemaTypes.Payload;
import org.hausfmt.SchemaTypes.Typ;
import org.hausfmt.TypeRule.After;
import org.hausfmt.TypeRule.Condition;

/**
 * Loads the rules of one schema file (spec/rules.md §8): its definitions in source order, the
 * steps of each in order, then the functions that no definition calls; the first error is thrown as
 * a {@link Fail} at its place. What passes is compiled: a {@link TypeRule} for each type with a rule,
 * and what it costs. Each part is paid from the load budget before it is made.
 */
final class RuleCheck {
  /** The most operations of a tag clause and of a case clause for one value (§7.4). */
  private static final int TAG_OPERATIONS = 32;
  private static final int CASE_OPERATIONS = 96;

  /** What a file's rules need of its types, which the schema loader made. */
  interface Shapes {
    /** The instance of a definition of the file. */
    Instance of(TypeDef def);

    /** The entries paid for a definition of the file. */
    long entries(TypeDef def);

    /** {@code type}, if its definition is a variant written directly, without parameters (§2.2, §4.2); else null. */
    Instance direct(Instance type);
  }

  /** A use of a pattern: what it is (§7.3), and its width (§7.5). */
  record Use(RulePatterns.Facts facts, int width) {}

  /** What the rule of a type, or a named pattern, costs. */
  static final class Certificate {
    /** The most operations that a clause takes for a value (§7.4). */
    long operations;
    /** The steps for each character of the tag, in a tag clause; -1 without one. */
    long tagSteps = -1;
    /** The arguments on which the case clauses take steps of their own (§7.5). */
    final List<RuleSteps.Argument> arguments = new ArrayList<>();
    final List<Use> uses = new ArrayList<>();
  }

  /** The rules of a file: the rule of each type that has one, and what each type and named pattern costs, by name. */
  record Rules(Map<TypeDef, TypeRule> byType, Map<String, Certificate> certificates) {}

  private final Shapes shapes;
  private final int unit;
  private final LoadCost cost;
  private final LoadMeter meter;
  private final RuleSteps steps;
  private final RuleKinds kinds;
  private final RulePatterns patterns;
  private final RuleProgram.Literals literals = new RuleProgram.Literals();
  private final Set<String> defined = new HashSet<>();
  private final Rules out = new Rules(new LinkedHashMap<>(), new HashMap<>());

  private RuleCheck(Shapes shapes, int unit, LoadCost cost, LoadMeter meter, RuleSteps steps) {
    this.shapes = shapes;
    this.unit = unit;
    this.cost = cost;
    this.meter = meter;
    this.kinds = new RuleKinds(meter);
    this.patterns = new RulePatterns(kinds);
    this.steps = steps;
  }

  /** Loads the rules of file {@code unit}, whose cost is added to {@code cost} and its clauses to {@code steps}. */
  static Rules check(SchemaSyntax.File f, int unit, Shapes shapes, LoadCost cost, LoadMeter meter, RuleSteps steps) {
    RuleCheck c = new RuleCheck(shapes, unit, cost, meter, steps);
    try {
      for (Object o : f.order) {
        if (o instanceof TypeDef d) {
          if (d.rule != null) {
            meter.at(unit, d.rule.pos());
            cost.enter(d, d.name, LoadCost.times(shapes.entries(d), LoadCost.ENTRY));
            c.type(d);
          }
          continue;
        }
        RuleAst.Def d = (RuleAst.Def) o;
        meter.at(unit, d.namePos());
        if (!c.defined.add(d.name())) {
          throw RuleKinds.invalid(d.namePos(), SchemaText.quote(d.name())
              + " is defined twice (character sets, patterns and functions share one namespace)");
        }
        cost.enter(d, d.name(), 0);
        if (d instanceof RuleAst.CharsDef chars) {
          c.patterns.define(chars, c::pay);
        } else if (d instanceof RuleAst.FnDef fn) {
          c.kinds.define(fn);
        } else {
          c.pattern((RuleAst.PatDef) d);
        }
      }
      c.kinds.uncalled(f.ruleDefs);
    } catch (Fail e) {
      throw new Fail(unit, e.pos, e.code, e.msg);
    }
    return c.out;
  }

  private void pay(long entries, int pos) {
    cost.add(entries, 0, unit, pos);
  }

  private static Fail tooLarge(int pos, String msg) {
    return new Fail(pos, ErrorCode.RULE_TOO_LARGE, msg);
  }

  // ── Texts (§4.1) ──

  private static void characters(String text, int pos) {
    if (text != null && SchemaText.isBlank(text)) {
      throw RuleKinds.invalid(pos, "a text of a rule (by, otherwise) is empty or holds only spaces");
    }
    int bad = text == null ? -1 : SchemaText.notShown(text);
    if (bad >= 0) {
      throw RuleKinds.invalid(pos, String.format("a text of a rule (by, otherwise) holds U+%04X, a control character", bad));
    }
  }

  private static void length(String text, int pos) {
    if (text != null && SchemaText.tooLong(text)) {
      throw tooLarge(pos, "a text of a rule (by, otherwise) has at most " + SchemaText.AUTHORS_TEXT + " characters");
    }
  }

  /** Checks that a condition that is an expression is of kind condition. */
  private void condition(Cond c, Map<String, Name> env) {
    Kind k = kinds.of(c.expr(), env);
    if (k != Kind.CONDITION) {
      throw RuleKinds.invalid(c.pos(), "a condition is of kind condition, found " + k.text);
    }
  }

  private static void inScope(Checked p, Map<String, Name> env) {
    for (RulePatterns.Capture c : p.captures) {
      env.put(c.node().name, new Name(c.node().integer() ? Kind.INTEGER : Kind.TEXT, true, c.absent()));
    }
  }

  // ── Patterns: size and ranges (§8.2, steps 3 and 4) ──

  /** The first failure of the intervals step, which comes after the sizes of a whole definition. */
  private Fail later;

  private void later(Fail f) {
    later = later == null ? f : later;
  }

  /** Pays for a use of a pattern and expands it, evaluating the ranges written in it. */
  private Expanded size(Checked p) {
    if (p.tooLarge != null) {
      throw p.tooLarge;
    }
    int pos = p.pattern.pos();
    cost.add(LoadCost.plus(p.facts.nodes(), p.entries), p.facts.pairs(), unit, pos);
    Map<PatNode, Range> ranges = new IdentityHashMap<>();
    for (RulePatterns.Capture c : p.captures) {
      PatNode n = c.node();
      if (n.integer()) {
        long lo = constant(n.lo);
        long hi = constant(n.hi);
        if (lo > hi) {
          later(RuleKinds.invalid(n.pos, "the range " + lo + ".." + hi + " of " + SchemaText.quote(n.name) + " is empty"));
        }
        ranges.put(n, new Range(lo, hi));
      }
    }
    return patterns.expand(p.pattern, ranges);
  }

  /** The value of an end of a capture's range (§5.4), a program of its own; 0 if it fails the 64-bit check. */
  private long constant(Expr e) {
    RuleProgram p = new RuleProgram(kinds, literals);
    Val v = p.compile(e, Map.of(), new HashMap<>(), this::pay);
    p.integer(v, e.pos());
    if (p.failure != null) {
      later(p.failure);
      return 0;
    }
    return v.literal.integer;
  }

  private RuleExpansion.Built automaton(Expanded x, boolean match, int pos, String what) {
    try {
      return x.expansion.automaton(patterns.sets, match);
    } catch (RuleExpansion.Ambiguous e) {
      String text = e.getMessage() == null ? "some text" : "a text that starts with \"" + SchemaText.quote(e.getMessage()) + "\"";
      throw RuleKinds.invalid(pos, what + " is ambiguous: " + text + " has two readings");
    }
  }

  // ── Named patterns (§8.2) ──

  private void pattern(RuleAst.PatDef d) {
    // Step 2: scope and kinds.
    Checked p = patterns.check(d.body(), Set.of());
    Map<String, Name> env = new HashMap<>();
    inScope(p, env);
    for (Cond c : d.conds()) {
      characters(c.otherwise(), c.pos());
      if (c.isMatch()) {
        throw RuleKinds.invalid(c.pos(), "the conditions of a named pattern are expressions: is can't stand there");
      }
      condition(c, env);
    }
    // Step 3: size, as if it were used alone.
    later = null;
    long before = cost.entries();
    Expanded x = size(p);
    RuleProgram program = new RuleProgram(kinds, literals);
    Map<String, Val> values = new HashMap<>();
    x.captures.forEach((name, slot) -> values.put(name, capture(program, x.marks.get(slot), -1)));
    Map<Object, Val> calls = new HashMap<>();
    for (Cond c : d.conds()) {
      length(c.otherwise(), c.pos());
      program.compile(c.expr(), values, calls, this::pay);
    }
    long entries = cost.entries() - before - p.facts.nodes();
    // Step 4: intervals.
    later(program.failure);
    if (later != null) {
      throw later;
    }
    // Step 5: ambiguity.
    RuleExpansion.Built built = automaton(x, false, d.pos(), "the pattern " + SchemaText.quote(d.name()));
    RulePatterns.Facts f = p.facts;
    long bound = RulePatterns.bound(d.body(), f, RulePatterns.lengthBounds(d.conds()));
    patterns.define(new Named(d, new RulePatterns.Facts(f.empty(), f.digits(), f.longest(), bound, f.nodes(), f.positions(),
        f.runs()), x, entries));
    Certificate c = new Certificate();
    c.uses.add(new Use(f, built.width()));
    out.certificates.put(d.name(), c);
  }

  /** The value of a capture; {@code argument}: the one whose text it is of. */
  private static Val capture(RuleProgram program, Mark m, int argument) {
    if (m.range() == null) {
      return program.value(Kind.TEXT).argument(argument, false);
    }
    return program.value(Kind.INTEGER).interval(m.range().lo(), m.range().hi());
  }

  // ── Types with rules (§8.2) ──

  /** An argument that a binder names: {@code index} of the value at {@code at}, null for the case's own. */
  private record Bound(Reach at, int index, Typ type, Kind kind, Val value) {}

  /** A match and what is checked after it, before the places of its values are known. */
  private record Matching(Bound text, Expanded expanded, Checked pattern, long bound, String otherwise, Val[] captures,
      Map<Integer, List<Checking>> uses) {}

  /** A condition and the operations it needs. */
  private record Checking(Val result, List<Val> needed, String message, List<Val> floats) {}

  /** A clause being checked. */
  private final class ClauseCheck {
    final Clause clause;
    /** What messages call it. */
    final String shown;
    final RuleProgram program = new RuleProgram(kinds, literals);
    final Map<String, Bound> names = new LinkedHashMap<>();
    final List<Checked> matches = new ArrayList<>();
    /** The conditions in order: a {@link Matching} or a {@link Checking}. */
    final List<Object> conditions = new ArrayList<>();
    final List<RuleExpansion.Built> automata = new ArrayList<>();
    final int most;

    ClauseCheck(String type, Clause clause, CaseType of) {
      this.clause = clause;
      this.shown = clause.isTag() ? "the tag clause of " + SchemaText.quote(type)
          : "the clause of " + SchemaText.quote(clause.binder().tag());
      this.most = clause.isTag() ? TAG_OPERATIONS : CASE_OPERATIONS;
      if (clause.isTag()) {
        names.put("tag", new Bound(null, 0, null, Kind.TEXT, program.value(Kind.TEXT).argument(0, true)));
      } else {
        bind(clause.binder(), of);
      }
    }

    // ── Step 1 ──

    /** Binds the names of the clause's binder; one that doesn't fit its case is {@code rule-invalid} (§4.2). */
    private void bind(Binder top, CaseType of) {
      record Work(Binder binder, CaseType of, Reach at) {}
      List<Work> work = new ArrayList<>(List.of(new Work(top, of, null)));
      while (!work.isEmpty()) {
        Work w = work.remove(work.size() - 1);
        List<Sub> subs = w.binder.subs();
        int args = w.of.payload == Payload.NONE ? 0 : w.of.items.length;
        if (subs.size() != args) {
          throw RuleKinds.invalid(w.binder.pos(), "the binder of " + SchemaText.quote(w.binder.tag()) + " has " + subs.size()
              + " name(s), and the case " + args + " argument(s)");
        }
        meter.step(1 + args);
        List<Work> inside = new ArrayList<>();
        for (int i = 0; i < args; i++) {
          Sub s = subs.get(i);
          Typ t = w.of.items[i];
          if (s.nested() != null) {
            Instance type = t.kind == SchemaTypes.Kind.REF ? shapes.direct(t.inst) : null;
            CaseType[] cases = type == null || type.body.vrt.open ? new CaseType[0] : type.body.vrt.cases;
            if (cases.length != 1 || !cases[0].tag.equals(s.nested().tag())) {
              throw RuleKinds.invalid(s.pos(), "a nested binder stands for a type defined as a closed variant with one case, "
                  + SchemaText.quote(s.nested().tag()));
            }
            program.operations(1);
            inside.add(new Work(s.nested(), cases[0], new Reach(w.at, i, type)));
          } else if (!s.skip()) {
            Kind k = kind(t);
            if (k == null) {
              throw RuleKinds.invalid(s.pos(), SchemaText.quote(s.name()) + " names an argument of a type that can only be skipped (_)");
            }
            Val v = program.value(k);
            if (k == Kind.TEXT || k == Kind.INT || k == Kind.DECIMAL || k == Kind.UINT64) {
              v.argument(names.size(), true);
            } else if (k == Kind.INTEGER) {
              v.interval(Long.parseLong(Decoder.low(t.kind)), Long.parseLong(Decoder.high(t.kind)));
            }
            if (names.put(s.name(), new Bound(w.at, i, t, k, v)) != null) {
              throw RuleKinds.invalid(s.pos(), "the binder binds " + SchemaText.quote(s.name()) + " twice");
            }
          }
        }
        // The first one inside next: in source order.
        Collections.reverse(inside);
        work.addAll(inside);
      }
    }

    // ── Step 2 ──

    void kinds() {
      if (clause.isTag()) {
        matches.add(patterns.check(clause.tagPat(), Set.of()));
        characters(clause.tagOtherwise(), clause.pos());
        return;
      }
      Map<String, Name> env = new HashMap<>();
      names.forEach((name, b) -> env.put(name, new Name(b.kind, false, false)));
      for (Cond c : clause.conds()) {
        if (c.isMatch()) {
          Bound s = names.get(c.isName());
          if (s == null || s.kind != Kind.TEXT) {
            throw RuleKinds.invalid(c.pos(), "is stands on a binder's name of a String; " + SchemaText.quote(c.isName()) + " is none");
          }
          Checked p = patterns.check(c.pat(), env.keySet());
          matches.add(p);
          inScope(p, env);
        } else {
          condition(c, env);
        }
        characters(c.otherwise(), c.pos());
      }
    }

    // ── Step 3, and what step 4 will say ──

    void size() {
      Map<String, Val> env = new HashMap<>();
      names.forEach((name, b) -> env.put(name, b.value));
      Map<Object, Val> calls = new HashMap<>();
      if (clause.isTag()) {
        conditions.add(match(names.get("tag"), matches.get(0), Map.of(), clause.tagOtherwise(), clause.pos(), env));
        length(clause.tagOtherwise(), clause.pos());
        return;
      }
      Map<String, Long> lengths = RulePatterns.lengthBounds(clause.conds());
      int matched = 0;
      for (Cond c : clause.conds()) {
        if (c.isMatch()) {
          pay(1, c.pos());
          conditions.add(match(names.get(c.isName()), matches.get(matched++), lengths, c.otherwise(), c.pos(), env));
        } else {
          String message = c.otherwise() != null ? c.otherwise() : TypeRule.DOES_NOT_HOLD;
          Set<Val> floats = new LinkedHashSet<>();
          for (RuleAst.Node n : c.expr().nodes()) {
            Bound b = n.op == Op.NAME ? names.get(n.name) : null;
            if (b != null && b.kind.isFloat()) {
              floats.add(b.value);
            }
          }
          program.operations(floats.size());
          conditions.add(checking(c, env, calls, message, List.copyOf(floats), RuleCheck.this::pay));
        }
        length(c.otherwise(), c.pos());
      }
    }

    private Checking checking(Cond c, Map<String, Val> env, Map<Object, Val> calls, String message, List<Val> floats,
        RuleProgram.Payer payer) {
      Val v = program.compile(c.expr(), env, calls, payer);
      List<Val> needed = program.need(v, most);
      operations();
      return new Checking(v, needed, message, floats);
    }

    private void operations() {
      if (program.operations() > most) {
        throw tooLarge(clause.pos(), shown + " takes more than " + most + " operations for one value (rules.md §7.4)");
      }
    }

    /** An {@code is} on {@code text}: paid for and expanded, the captures it writes put in {@code env}. */
    private Matching match(Bound text, Checked p, Map<String, Long> lengths, String otherwise, int pos, Map<String, Val> env) {
      Expanded x = RuleCheck.this.size(p);
      meter.step(x.marks.size());
      // The is, each capture and its range, and each use of a named pattern with conditions.
      program.operations(1 + x.marks.size() + x.marks.stream().filter(m -> m.range() != null).count());
      operations();
      Val[] captures = new Val[x.marks.size()];
      Map<Integer, List<Checking>> uses = new HashMap<>();
      for (int slot = 0; slot < captures.length; slot++) {
        Mark m = x.marks.get(slot);
        if (m.use() == null) {
          captures[slot] = capture(program, m, text.value.argument);
          continue;
        }
        Map<String, Val> own = new HashMap<>();
        m.use().expanded.captures.forEach((name, i) -> own.put(name, captures[m.first() + i]));
        Map<Object, Val> calls = new HashMap<>();
        List<Checking> checks = new ArrayList<>();
        for (Cond c : m.use().def.conds()) {
          checks.add(checking(c, own, calls, c.otherwise(), List.of(), RuleProgram.Payer.PAID));
        }
        uses.put(slot, checks);
      }
      x.captures.forEach((name, slot) -> env.put(name, captures[slot]));
      return new Matching(text, x, p, clause.isTag() ? -1 : RulePatterns.bound(p.pattern, p.facts, lengths), otherwise, captures, uses);
    }

    // ── Step 5 ──

    void automata(Certificate certificate) {
      for (Object c : conditions) {
        if (!(c instanceof Matching m)) {
          continue;
        }
        RuleExpansion.Built b = automaton(m.expanded, true, m.pattern.pattern.pos(), clause.isTag() ? "the tag pattern" : "the pattern");
        automata.add(b);
        certificate.uses.add(new Use(m.pattern.facts, b.width()));
        program.steps(m.text.value.argument, 2L * b.width());
        if (clause.isTag() && !m.expanded.expansion.onlyTags(patterns.sets)) {
          throw RuleKinds.invalid(clause.pos(), "a tag clause's pattern accepts only tags: [A-Z][A-Za-z0-9_]*, never the empty text");
        }
      }
    }

    void steps(Instance type, Certificate certificate) {
      List<RuleSteps.Argument> arguments = new ArrayList<>();
      for (Bound b : names.values()) {
        long n = b.value.argument < 0 ? 0 : program.steps(b.value.argument);
        if (n > RuleSteps.MAX) {
          throw tooLarge(clause.pos(), shown + " takes " + n + " steps for each character of "
              + (clause.isTag() ? "the tag" : "an argument") + ", at most " + RuleSteps.MAX + " (rules.md §7.5)");
        }
        if (clause.isTag()) {
          certificate.tagSteps = n;
        } else if (n > 0) {
          arguments.add(new RuleSteps.Argument(clause.binder().tag(), b.at, b.index, n));
        }
      }
      if (!clause.isTag()) {
        steps.add(type, unit, clause.pos(), arguments);
        certificate.arguments.addAll(arguments);
      }
    }

    // ── What passes ──

    TypeRule.Clause compiled() {
      // First what reads values, which gives them their places; then the matches, whose captures may have none.
      meter.step(conditions.size() + names.size());
      Condition[] run = new Condition[conditions.size()];
      Map<Checking, Condition> done = new IdentityHashMap<>();
      for (Object c : conditions) {
        if (c instanceof Checking e) {
          done.put(e, compiled(e));
        } else {
          ((Matching) c).uses.values().forEach(checks -> checks.forEach(e -> done.put(e, compiled(e))));
        }
      }
      int automaton = 0;
      for (int i = 0; i < run.length; i++) {
        run[i] = conditions.get(i) instanceof Matching m
            ? Condition.of(new TypeRule.Match(program.place(m.text.value), m.bound, automata.get(automaton++).automaton(),
                after(m, done), m.otherwise))
            : done.get((Checking) conditions.get(i));
      }
      // The arguments that something reads, and the way to them.
      List<TypeRule.Step> way = new ArrayList<>();
      Map<Reach, Integer> reached = new IdentityHashMap<>();
      List<TypeRule.Argument> arguments = new ArrayList<>();
      for (Bound b : names.values()) {
        if (b.value.place >= 0) {
          arguments.add(new TypeRule.Argument(new TypeRule.Step(reach(b.at, way, reached), b.index), valueKind(b.kind), b.value.place));
        }
      }
      TypeRule.Clause c = new TypeRule.Clause(way.toArray(TypeRule.Step[]::new), arguments.toArray(TypeRule.Argument[]::new), run,
          program.literals(), program.size(), (int) program.operations());
      return !clause.isTag() && clause.binder().subs().isEmpty() ? c.settled() : c;
    }

    private Condition compiled(Checking c) {
      return program.condition(c.result, c.needed, c.message, c.floats);
    }

    private After[] after(Matching m, Map<Checking, Condition> done) {
      After[] out = new After[m.captures.length];
      for (int slot = 0; slot < out.length; slot++) {
        Mark mark = m.expanded.marks.get(slot);
        List<Checking> checks = m.uses.get(slot);
        Range r = mark.range();
        out[slot] = new After(slot, checks == null ? m.captures[slot].place : -1, r != null, r == null ? 0 : r.lo(),
            r == null ? 0 : r.hi(), checks == null ? null : checks.stream().map(done::get).toArray(Condition[]::new));
      }
      return out;
    }

    /** The number of the value a binder reaches at {@code r}, 0 being the case's own; the steps to it added once. */
    private int reach(Reach r, List<TypeRule.Step> way, Map<Reach, Integer> reached) {
      List<Reach> missing = new ArrayList<>();
      for (; r != null && !reached.containsKey(r); r = r.from()) {
        missing.add(r);
      }
      int at = r == null ? 0 : reached.get(r);
      for (int i = missing.size() - 1; i >= 0; i--) {
        way.add(new TypeRule.Step(at, missing.get(i).index()));
        at = way.size();
        reached.put(missing.get(i), at);
      }
      return at;
    }
  }

  private static TypeRule.Kind valueKind(Kind k) {
    return switch (k) {
      case TEXT -> TypeRule.Kind.TEXT;
      case BYTES, COLLECTION -> TypeRule.Kind.COUNT;
      case INT, UINT64, DECIMAL -> TypeRule.Kind.EXACT;
      case FLOAT32 -> TypeRule.Kind.FLOAT32;
      case FLOAT64 -> TypeRule.Kind.FLOAT64;
      default -> TypeRule.Kind.INTEGER;
    };
  }

  /** The kind of a binder's name for an argument of type {@code t} (§4.2), or null if it can only be skipped. */
  private static Kind kind(Typ t) {
    return switch (t.kind) {
      case STRING -> Kind.TEXT;
      case BYTES -> Kind.BYTES;
      case ARRAY, MAP -> Kind.COLLECTION;
      case INT8, INT16, INT32, INT64, UINT8, UINT16, UINT32 -> Kind.INTEGER;
      case INT -> Kind.INT;
      case UINT64 -> Kind.UINT64;
      case DECIMAL -> Kind.DECIMAL;
      case FLOAT32 -> Kind.FLOAT32;
      case FLOAT64 -> Kind.FLOAT64;
      default -> null;
    };
  }

  private void type(TypeDef d) {
    RuleAst.Rule rule = d.rule;
    // Step 1: the place.
    Instance type = shapes.direct(shapes.of(d));
    if (type == null) {
      throw RuleKinds.invalid(d.pos, "a rule stands only on a variant written directly as the type's definition, without parameters"
          + "; put it on a type of its own, such as `type Email = closed < Email String >`");
    }
    if (rule.clauses().isEmpty()) {
      throw RuleKinds.invalid(rule.pos(), "by without a clause");
    }
    if (rule.examples().stream().allMatch(RuleAst.Example::ok) || rule.examples().stream().noneMatch(RuleAst.Example::ok)) {
      throw RuleKinds.invalid(rule.pos(), "a rule has at least one ok and one bad example");
    }
    meter.step(d.ty.cases.size() + rule.clauses().size() + rule.examples().size());
    Set<String> own = new HashSet<>();
    for (SchemaSyntax.CaseDef c : d.ty.cases) {
      own.add(c.tag);
    }
    List<ClauseCheck> clauses = new ArrayList<>();
    Set<String> tags = new HashSet<>();
    for (Clause c : rule.clauses()) {
      String tag = c.isTag() ? null : c.binder().tag();
      if (!tags.add(tag)) {
        throw RuleKinds.invalid(c.pos(), c.isTag() ? "a type has at most one tag clause" : "two clauses for the case " + SchemaText.quote(tag));
      }
      if (!c.isTag() && !own.contains(tag)) {
        throw RuleKinds.invalid(c.binder().pos(), SchemaText.quote(tag) + " is not a case written in the variant " + SchemaText.quote(d.name));
      }
      clauses.add(new ClauseCheck(d.name, c, c.isTag() ? null : type.body.vrt.caseOf(tag)));
    }
    if (tags.contains(null)) {
      for (Clause c : rule.clauses()) {
        if (!c.isTag() && type.body.vrt.caseOf(c.binder().tag()).payload != Payload.NONE) {
          throw RuleKinds.invalid(c.pos(), "beside a tag clause, which refuses every case with a payload, the clause of "
              + SchemaText.quote(c.binder().tag()) + " is never reached");
        }
      }
    }
    // Step 2: scope and kinds.
    characters(rule.by(), rule.pos());
    clauses.forEach(ClauseCheck::kinds);
    // Step 3: size.
    length(rule.by(), rule.pos());
    later = null;
    for (ClauseCheck c : clauses) {
      c.size();
      later(c.program.failure);
    }
    // Step 4: intervals.
    if (later != null) {
      throw later;
    }
    // Step 5: patterns. Step 6: the steps for each character.
    Certificate certificate = new Certificate();
    clauses.forEach(c -> c.automata(certificate));
    clauses.forEach(c -> c.steps(type, certificate));
    // Step 7: examples, values of the shape (not run).
    for (RuleAst.Example x : rule.examples()) {
      String why = Decoder.shapeError(type.ref, x.value());
      if (why != null) {
        throw RuleKinds.invalid(x.pos(), "the example is not a value of " + SchemaText.quote(d.name) + ": " + why);
      }
    }
    TypeRule.Clause tag = null;
    Map<String, TypeRule.Clause> cases = new HashMap<>();
    for (ClauseCheck c : clauses) {
      certificate.operations = Math.max(certificate.operations, c.program.operations());
      if (c.clause.isTag()) {
        tag = c.compiled();
      } else {
        cases.put(c.clause.binder().tag(), c.compiled());
      }
    }
    out.byType.put(d, new TypeRule(tag, cases));
    out.certificates.put(d.name, certificate);
  }
}
