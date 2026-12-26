package org.hausfmt;

import java.math.BigInteger;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.hausfmt.RuleAst.Cond;
import org.hausfmt.RuleAst.Expr;
import org.hausfmt.RuleAst.Op;
import org.hausfmt.RuleAst.P;
import org.hausfmt.RuleAst.Pat;
import org.hausfmt.RuleAst.PatNode;
import org.hausfmt.RuleKinds.Kind;
import org.hausfmt.SchemaSyntax.Fail;

/**
 * The character sets and named patterns of a schema file, and what the load checks need of its
 * patterns (spec/rules.md §5, §7.3): what each stands for is known by arithmetic before it is
 * expanded, and a named pattern is expanded once, where it is defined.
 */
final class RulePatterns {
  /** The digits of an integer capture (§5.4). */
  private static final int DIGITS = 18;

  /** What a pattern is, its named patterns inlined; its longest text and its bound (§9.2) are -1 for none. */
  record Facts(boolean empty, boolean digits, long longest, long bound, long nodes, long positions, long runs) {
    /** The pairs that a use of the pattern adds to the load cost (§7.3). */
    long pairs() {
      return LoadCost.times(positions, LoadCost.plus(positions, runs));
    }
  }

  /** A capture that a pattern writes itself, not one of its named patterns. */
  record Capture(PatNode node, boolean absent) {}

  /** A pattern whose names and kinds are checked. */
  static final class Checked {
    final Pat pattern;
    final Facts facts;
    final List<Capture> captures = new ArrayList<>();
    /** The entries of the conditions and ranges in the named patterns it uses (§7.2). */
    long entries;
    /** The first mistake of its size: an integer capture of too many digits. */
    Fail tooLarge;

    private Checked(Pat pattern, Facts facts) {
      this.pattern = pattern;
      this.facts = facts;
    }
  }

  /** The range of an integer capture (§5.4). */
  record Range(long lo, long hi) {}

  /**
   * What a slot of an expansion is: a capture, with its range if it is an integer; or the use of a
   * named pattern with conditions, whose own captures have the slots from {@code first} on that
   * {@link Named#captures} says.
   */
  record Mark(PatNode capture, Range range, Named use, int first) {}

  /** A pattern, expanded: per slot, what it is; and the slots of the captures it writes itself. */
  static final class Expanded {
    final RuleExpansion expansion;
    final List<Mark> marks = new ArrayList<>();
    final Map<String, Integer> captures = new HashMap<>();

    private Expanded(LoadMeter meter) {
      expansion = new RuleExpansion(meter);
    }
  }

  /** A named pattern, checked. */
  static final class Named {
    final RuleAst.PatDef def;
    final Facts facts;
    final Expanded expanded;
    /** What each use of it adds to the load cost: its conditions and ranges, those of patterns inside included. */
    final long entries;

    Named(RuleAst.PatDef def, Facts facts, Expanded expanded, long entries) {
      this.def = def;
      this.facts = facts;
      this.expanded = expanded;
      this.entries = entries;
    }

    /** Whether it has captures or conditions, also through other patterns: it can't be repeated (§5.4). */
    boolean tagged() {
      return !expanded.marks.isEmpty() || !def.conds().isEmpty();
    }
  }

  private final RuleKinds kinds;
  /** Each set's runs {@code [lo, hi, …]}, sorted and merged, by its number. */
  final List<int[]> sets = new ArrayList<>();
  private final Map<String, Integer> named = new HashMap<>();
  private final Map<Long, Integer> ranges = new HashMap<>();
  private final Map<String, Named> patterns = new HashMap<>();

  RulePatterns(RuleKinds kinds) {
    this.kinds = kinds;
    set("digit", '0', '9');
    set("upper", 'A', 'Z');
    set("lower", 'a', 'z');
    set("alpha", 'A', 'Z', 'a', 'z');
    set("alnum", '0', '9', 'A', 'Z', 'a', 'z');
  }

  private void set(String name, int... runs) {
    named.put(name, sets.size());
    sets.add(runs);
  }

  void define(Named p) {
    patterns.put(p.def.name(), p);
  }

  // ── Character sets (§5.2) ──

  /** Adds a character set, whose name is new; its runs are paid before they are copied and merged. */
  void define(RuleAst.CharsDef d, RuleProgram.Payer payer) {
    List<int[]> parts = new ArrayList<>();
    kinds.meter.step(d.items().size());
    for (RuleAst.CItem item : d.items()) {
      int[] part;
      if (item.ref() != null) {
        Integer set = named.get(item.ref());
        if (set == null) {
          throw RuleKinds.invalid(item.pos(), SchemaText.quote(item.ref()) + " is not a character set defined before");
        }
        part = sets.get(set);
      } else if (item.to() != null) {
        part = range(item.pos(), item.from(), item.to());
      } else {
        int cp = one(item.pos(), item.from(), "an item of a character set");
        part = new int[] {cp, cp};
      }
      parts.add(part);
      payer.pay(part.length / 2, d.pos());
      kinds.meter.step(part.length / 2);
    }
    set(d.name(), union(parts));
  }

  private static int one(int pos, String text, String what) {
    if (text.isEmpty() || text.codePointCount(0, text.length()) != 1) {
      throw RuleKinds.invalid(pos, what + " is one character");
    }
    return text.codePointAt(0);
  }

  /** A range of characters {@code "a".."f"} (§5.1). */
  private static int[] range(int pos, String from, String to) {
    int a = one(pos, from, "each end of a range of characters");
    int b = one(pos, to, "each end of a range of characters");
    boolean same = a >= '0' && b <= '9' && a <= '9' && b >= '0' || a >= 'a' && b <= 'z' && a <= 'z' && b >= 'a'
        || a >= 'A' && b <= 'Z' && a <= 'Z' && b >= 'A' || a >= 0x80 && b >= 0x80;
    if (!same) {
      throw RuleKinds.invalid(pos, "the ends of a range of characters are both digits, both lowercase or both uppercase ASCII"
          + " letters, or both beyond ASCII");
    }
    if (a > b) {
      throw RuleKinds.invalid(pos, "a range of characters runs from the smaller end to the larger");
    }
    return new int[] {a, b};
  }

  /** The union of sets, sorted and merged into maximal runs. */
  private static int[] union(List<int[]> parts) {
    long[] runs = new long[parts.stream().mapToInt(p -> p.length / 2).sum()];
    int n = 0;
    for (int[] p : parts) {
      for (int i = 0; i < p.length; i += 2) {
        runs[n++] = (long) p[i] << 32 | p[i + 1];
      }
    }
    Arrays.sort(runs);
    int[] out = new int[2 * n];
    int size = 0;
    for (long run : runs) {
      int lo = (int) (run >>> 32);
      int hi = (int) run;
      if (size > 0 && lo <= out[size - 1] + 1) {
        out[size - 1] = Math.max(out[size - 1], hi);
      } else {
        out[size++] = lo;
        out[size++] = hi;
      }
    }
    return Arrays.copyOf(out, size);
  }

  private static boolean digitsOnly(int[] set) {
    return set[0] >= '0' && set[set.length - 1] <= '9';
  }

  // ── Scope and kinds (§8.2, step 2) ──

  /** Checks a pattern as written, whose captures may not be named as {@code taken}. */
  Checked check(Pat p, Set<String> taken) {
    int n = p.nodes().size();
    kinds.meter.step(n);
    // From the whole to its parts: whether they stand in a repetition, or in an option or alternative.
    boolean[] repeated = new boolean[n];
    boolean[] optional = new boolean[n];
    for (int i = n - 1; i >= 0; i--) {
      PatNode x = p.nodes().get(i);
      for (int part : x.parts) {
        repeated[part] = repeated[i] || x.kind == P.STAR || x.kind == P.COUNT;
        optional[part] = optional[i] || x.kind == P.OPT || x.kind == P.ALT;
      }
    }
    Facts[] facts = new Facts[n];
    List<Capture> captures = new ArrayList<>();
    Set<String> mine = new HashSet<>();
    long entries = 0;
    Fail tooLarge = null;
    for (int i = 0; i < n; i++) {
      PatNode x = p.nodes().get(i);
      if (x.kind == P.REF && !named.containsKey(x.name)) {
        Named ref = patterns.get(x.name);
        if (ref == null) {
          throw RuleKinds.invalid(x.pos, SchemaText.quote(x.name) + " is not a character set or pattern defined before");
        }
        if (repeated[i] && ref.tagged()) {
          throw RuleKinds.invalid(x.pos, "the pattern " + SchemaText.quote(x.name)
              + " has captures or conditions, so it can't stand in a repetition");
        }
        entries = LoadCost.plus(entries, ref.entries);
        facts[i] = ref.facts;
        continue;
      }
      facts[i] = facts(x, facts);
      if (x.kind != P.CAPTURE) {
        continue;
      }
      if (repeated[i]) {
        throw RuleKinds.invalid(x.pos, "a capture can't stand in a repetition (write p for p*1, p? for p*0..1)");
      }
      if (taken.contains(x.name) || !mine.add(x.name)) {
        throw RuleKinds.invalid(x.pos, "the name " + SchemaText.quote(x.name) + " is bound twice");
      }
      captures.add(new Capture(x, optional[i]));
      if (x.integer()) {
        integer(x, facts[i]);
        if ((facts[i].longest < 0 || facts[i].longest > DIGITS) && tooLarge == null) {
          tooLarge = new Fail(x.pos, ErrorCode.RULE_TOO_LARGE, "an integer capture reads at most " + DIGITS + " digits");
        }
      }
    }
    Checked c = new Checked(p, facts[n - 1]);
    c.captures.addAll(captures);
    c.entries = entries;
    c.tooLarge = tooLarge;
    return c;
  }

  private void integer(PatNode x, Facts f) {
    if (!f.digits) {
      throw RuleKinds.invalid(x.pos, "an integer capture reads digits only (0-9), as written");
    }
    if (f.empty) {
      throw RuleKinds.invalid(x.pos, "an integer capture doesn't accept the empty text");
    }
    for (Expr end : List.of(x.lo, x.hi)) {
      if (kinds.of(end, Map.of()) != Kind.INTEGER) {
        throw RuleKinds.invalid(end.pos(), "the ends of a capture's range are constant integer expressions");
      }
    }
  }

  /** What a node is, by what its parts are (§7.3, §9.2). */
  private Facts facts(PatNode x, Facts[] of) {
    switch (x.kind) {
      case LITERAL: {
        int n = x.text.codePointCount(0, x.text.length());
        return new Facts(n == 0, x.text.chars().allMatch(c -> c >= '0' && c <= '9'), n, n, 1L + n, n, n);
      }
      case RANGE:
        return new Facts(false, digitsOnly(range(x.pos, x.text, x.to)), 1, 1, 1, 1, 1);
      case REF: {
        int[] set = sets.get(named.get(x.name));
        return new Facts(false, digitsOnly(set), 1, 1, 1, 1, set.length / 2);
      }
      case SEQ, ALT: {
        boolean seq = x.kind == P.SEQ;
        Facts all = new Facts(seq, true, 0, 0, 1, 0, 0);
        for (int p : x.parts) {
          Facts f = of[p];
          all = new Facts(seq ? all.empty && f.empty : all.empty || f.empty, all.digits && f.digits,
              longest(seq, all.longest, f.longest), longest(seq, all.bound, f.bound), LoadCost.plus(all.nodes, f.nodes),
              LoadCost.plus(all.positions, f.positions), LoadCost.plus(all.runs, f.runs));
        }
        return all;
      }
      case CAPTURE: {
        Facts f = of[x.parts[0]];
        return new Facts(f.empty, f.digits, f.longest, f.bound, LoadCost.plus(1, f.nodes), f.positions, f.runs);
      }
      case OPT: {
        Facts f = of[x.parts[0]];
        return new Facts(true, f.digits, f.longest, f.bound, LoadCost.plus(1, f.nodes), f.positions, f.runs);
      }
      case STAR: {
        Facts f = of[x.parts[0]];
        long none = f.longest == 0 ? 0 : -1;
        return new Facts(true, f.digits, none, none, LoadCost.plus(1, f.nodes), f.positions, f.runs);
      }
      default: {
        Facts f = of[x.parts[0]];
        if (x.most != null && x.most.compareTo(x.least) < 0) {
          throw RuleKinds.invalid(x.pos, "a count runs from the smaller number to the larger");
        }
        long least = saturated(x.least);
        boolean open = x.most == null;
        // One star after the copies, or the last copies in options.
        long copies = open ? LoadCost.plus(least, 1) : saturated(x.most);
        long more = open ? 1 : copies - least;
        // `p*0` counts like `p*1`: what it repeats is written.
        long counted = Math.max(copies, 1);
        long none = f.longest == 0 ? 0 : -1;
        return new Facts(least == 0 || f.empty, f.digits,
            open ? none : f.longest < 0 && copies > 0 ? -1 : LoadCost.times(copies, Math.max(0, f.longest)),
            open ? none : f.bound < 0 && copies > 0 ? -1 : LoadCost.times(copies, Math.max(0, f.bound)),
            LoadCost.plus(LoadCost.plus(1, LoadCost.times(counted, f.nodes)), more),
            LoadCost.times(counted, f.positions), LoadCost.times(counted, f.runs));
      }
    }
  }

  private static long saturated(BigInteger n) {
    return n.bitLength() > 40 ? 1L << 40 : n.longValue();
  }

  /** The longest text (or the bound) of a sequence (the sum) or an alternative (the larger); -1 for none. */
  private static long longest(boolean seq, long a, long b) {
    if (a < 0 || b < 0) {
      return -1;
    }
    return seq ? LoadCost.plus(a, b) : Math.max(a, b);
  }

  // ── The bound by len (§9.2) ──

  /** The smallest {@code n} of the conditions written exactly {@code len(c) <= n}, by the name of {@code c}. */
  static Map<String, Long> lengthBounds(List<Cond> conds) {
    Map<String, Long> out = new HashMap<>();
    for (Cond c : conds) {
      if (c.isMatch() || c.expr().nodes().size() != 4) {
        continue;
      }
      List<RuleAst.Node> n = c.expr().nodes();
      if (n.get(0).op == Op.NAME && n.get(1).op == Op.LEN && n.get(2).op == Op.NUMBER && !n.get(2).literal().minus()
          && n.get(3).op == Op.LE && n.stream().noneMatch(x -> x.parens)) {
        Long most = n.get(2).literal().number().asLong();
        out.merge(n.get(0).name, most == null ? Long.MAX_VALUE : most, Math::min);
      }
    }
    return out;
  }

  /** The bound of a pattern with the conditions beside it: the smaller of its own and that of the capture around it all. */
  static long bound(Pat p, Facts f, Map<String, Long> lengths) {
    PatNode root = p.root();
    Long most = root.kind == P.CAPTURE && !root.parens ? lengths.get(root.name) : null;
    return most == null ? f.bound : f.bound < 0 ? most : Math.min(most, f.bound);
  }

  // ── Expanding ──

  /** Expands a pattern that is checked and paid for; {@code of} gives the range of each integer capture written in it. */
  Expanded expand(Pat p, Map<PatNode, Range> of) {
    Expanded out = new Expanded(kinds.meter);
    RuleExpansion x = out.expansion;
    int[] start = new int[p.nodes().size()]; // where the run of each node starts
    kinds.meter.step(start.length);
    for (int i = 0; i < start.length; i++) {
      PatNode n = p.nodes().get(i);
      start[i] = n.parts.length == 0 ? x.end() : start[n.parts[0]];
      switch (n.kind) {
        case LITERAL -> {
          kinds.meter.step(n.text.length());
          n.text.codePoints().forEach(cp -> x.set(number(cp, cp)));
          x.seq(n.text.codePointCount(0, n.text.length()), start[i]);
        }
        case RANGE -> x.set(number(n.text.codePointAt(0), n.to.codePointAt(0)));
        case REF -> {
          Integer set = named.get(n.name);
          if (set != null) {
            x.set(set);
          } else {
            use(patterns.get(n.name), start[i], out);
          }
        }
        case SEQ -> x.seq(n.parts.length, start[i]);
        case ALT -> x.alt(n.parts.length, start[i]);
        case OPT -> x.opt(start[i]);
        case STAR -> x.star(start[i]);
        case COUNT -> x.repeat(start[i], n.least.intValueExact(), n.most == null ? -1 : n.most.intValueExact());
        case CAPTURE -> {
          out.captures.put(n.name, x.tag(start[i]));
          out.marks.add(new Mark(n, of.get(n), null, 0));
        }
      }
    }
    return out;
  }

  private static void use(Named p, int start, Expanded out) {
    int first = out.expansion.slots();
    out.expansion.append(p.expanded.expansion);
    out.marks.addAll(p.expanded.marks.stream()
        .map(m -> m.use == null ? m : new Mark(null, null, m.use, m.first + first)).toList());
    if (!p.def.conds().isEmpty()) {
      out.expansion.tag(start);
      out.marks.add(new Mark(null, null, p, first));
    }
  }

  /** The number of the set of the characters from {@code lo} to {@code hi}: one for each range. */
  private int number(int lo, int hi) {
    return ranges.computeIfAbsent((long) lo << 32 | hi, k -> {
      sets.add(new int[] {lo, hi});
      return sets.size() - 1;
    });
  }
}
