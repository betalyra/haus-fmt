package org.hausfmt;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.IntConsumer;
import org.hausfmt.SchemaSyntax.Fail;
import org.hausfmt.SchemaSyntax.Ty;
import org.hausfmt.SchemaSyntax.TyKind;
import org.hausfmt.SchemaSyntax.TypeDef;
import org.hausfmt.SchemaTypes.Kind;

/**
 * The types of a schema's files as they are written (spec §14, "The compiled schema"): each type
 * expression a node, and what follows from the nodes alone, before any instance is made: what names
 * stand for, recursion that no value ends (§9.9, §9.10), types that spread themselves, and how many
 * entries each definition has.
 *
 * <p>The nodes of all files are in one list, a node after those inside it, so the nodes of a
 * definition are one run of it. A type nests at most 128 levels deep as it is written, and only that
 * is read by recursion: references between definitions are followed with lists, each once (spec §14,
 * "The work of loading").
 */
final class SchemaGraph {
  private static final int[] NONE = new int[0];

  /** A type expression. */
  static final class Node {
    /** What it is; {@code VARIANT} without members for {@code Result}, whose arguments are {@link #parts}. */
    final Kind kind;
    /** The definition it is in, and its offset in the file. */
    final int def;
    final int pos;
    /** The arguments of a name, or of a prelude type. */
    int[] parts = NONE;
    /** A {@code REF}: the definition it names. A {@code PARAM}: its place among the parameters. */
    int to;
    /** A {@code TIME}: the type's name. */
    String time;
    /** A record or variant as written: its members, null for other nodes. */
    Member[] members;
    boolean closed;
    // Where the names from it end: a node that is no name, or a parameter of its definition (-1 if
    // none); and the same through Secrets, which are counted.
    int end;
    int endParam = -1;
    int secrets;
    int secretsParam = -1;
    // A record or variant: how many members it has after its spreads, and the first of its fields
    // that schema-based JSON has another use for (spec §16.3); and how many of those written bring
    // one or more, which stand first, before the spreads of types without members.
    long size;
    String reserved;
    int filled;

    Node(Kind kind, int def, int pos) {
      this.kind = kind;
      this.def = def;
      this.pos = pos;
    }
  }

  /** A field, a case or a spread of a record or variant, as written. */
  static final class Member {
    final int pos;
    /** The number of the key or tag; -1 for a spread. */
    final int name;
    /** The key or tag: one string for every use of its number. */
    final String text;
    final boolean optional;
    /** The type of a field, the arguments of a case. */
    final int[] parts;
    final String deprecated;
    /** A spread: the definition it names. */
    final int spread;

    private Member(int pos, int name, String text, boolean optional, int[] parts, String deprecated, int spread) {
      this.pos = pos;
      this.name = name;
      this.text = text;
      this.optional = optional;
      this.parts = parts;
      this.deprecated = deprecated;
      this.spread = spread;
    }
  }

  /** A type definition. */
  static final class Def {
    final int unit;
    final TypeDef type;
    final String id;
    /** Of a standard module: it adds nothing to the load cost, and can't be spread. */
    final boolean standard;
    final boolean stream;
    /** The {@code @deprecated} message, null if not deprecated. */
    final String deprecated;
    /** Its nodes, from {@code start} to {@code end}; its type is {@code root}, for a Stream that of an item. */
    int start;
    int end;
    int root = -1;
    /** Its entries: its nodes, and the members of its records and variants after their spreads. */
    long size;
    /** The entries paid for it, those of its instances included. */
    long paid;

    Def(int unit, TypeDef type, String id, boolean standard) {
      this.unit = unit;
      this.type = type;
      this.id = id;
      this.standard = standard;
      this.stream = type.ty.kind == TyKind.NAME && type.ty.name.equals("Stream");
      this.deprecated = SchemaSyntax.deprecated(type.attrs);
    }

    boolean generic() {
      return !type.params.isEmpty();
    }
  }

  /** A file: its types, and the names in scope in it. */
  interface Unit {
    List<TypeDef> types();

    /** The part of its types' ids before {@code #}. */
    String id();

    boolean standard();

    /** The number of the definition that {@code name} stands for, own or imported; -1 if none. */
    int find(String name);

    /** Whether {@code name} is imported from std/time. */
    boolean time(String name);
  }

  final List<Def> defs = new ArrayList<>();
  final List<Node> nodes = new ArrayList<>();
  final SchemaTypes.Names names = new SchemaTypes.Names();
  /** The definitions, each after those it spreads and those its names stand for. */
  int[] order;

  private final List<? extends Unit> units;
  private final SchemaWarnings warnings;
  private final LoadMeter meter;

  /** Declares the types of the files: their definitions are numbered file by file, in source order. */
  SchemaGraph(List<? extends Unit> units, SchemaWarnings warnings, LoadMeter meter) {
    this.units = units;
    this.warnings = warnings;
    this.meter = meter;
    for (int u = 0; u < units.size(); u++) {
      Unit unit = units.get(u);
      for (TypeDef t : unit.types()) {
        String id = unit.id().isEmpty() ? t.name : unit.id() + "#" + t.name;
        defs.add(new Def(u, t, id, unit.standard()));
      }
    }
  }

  /** Reads the types and checks every rule of spec §14 that needs no instance. */
  void build() {
    for (int d = 0; d < defs.size(); d++) {
      new Reader(d).read();
      at(d);
      meter.step(1 + defs.get(d).type.params.size() + defs.get(d).end - defs.get(d).start);
    }
    follow(true);
    follow(false);
    growth();
    order = order();
    for (int d : order) {
      size(d);
    }
  }

  /** Steps are counted for the definition {@code def} from here on. */
  void at(int def) {
    meter.at(defs.get(def).unit, defs.get(def).type.pos);
  }

  Fail fail(int def, int pos, ErrorCode code, String reason) {
    return new Fail(defs.get(def).unit, pos, code, reason);
  }

  /** A mistake of a definition as a whole. */
  Fail fail(int def, ErrorCode code, String reason) {
    return fail(def, defs.get(def).type.pos, code, reason);
  }

  String shown(int def) {
    return SchemaText.quote(defs.get(def).type.name);
  }

  /** Calls {@code f} on the nodes right inside a node, in order. */
  static void inside(Node n, IntConsumer f) {
    for (int p : n.parts) {
      f.accept(p);
    }
    if (n.members != null) {
      for (Member m : n.members) {
        for (int p : m.parts) {
          f.accept(p);
        }
      }
    }
  }

  // ── Reading ──

  /** Reads the type of a definition into nodes. */
  private final class Reader {
    final int def;
    final Def d;
    final Unit unit;
    final Map<String, Integer> params = new HashMap<>();

    Reader(int def) {
      this.def = def;
      this.d = defs.get(def);
      this.unit = units.get(d.unit);
      for (String p : d.type.params) {
        params.put(p, params.size());
      }
    }

    void read() {
      d.start = nodes.size();
      Ty ty = d.type.ty;
      if (d.stream) {
        arity(ty, 1);
        d.root = type(ty.args.get(0));
        add(Kind.ANY, ty.pos); // the Stream itself: a node that nothing refers to
      } else {
        d.root = type(ty);
      }
      d.end = nodes.size();
    }

    private Node add(Kind kind, int pos) {
      Node n = new Node(kind, def, pos);
      n.end = nodes.size();
      nodes.add(n);
      return n;
    }

    private void arity(Ty t, int takes) {
      if (t.args.size() != takes) {
        throw fail(def, t.pos, ErrorCode.WRONG_ARITY,
            SchemaText.quote(t.name) + " takes " + takes + " argument(s), found " + t.args.size());
      }
    }

    private int[] types(List<Ty> ts) {
      int[] out = new int[ts.size()];
      for (int i = 0; i < out.length; i++) {
        out[i] = type(ts.get(i));
      }
      return out;
    }

    /** The number of the node of a type expression, after those inside it. */
    int type(Ty t) {
      switch (t.kind) {
        case PARAM -> {
          Integer p = params.get(t.name);
          if (p == null) {
            throw fail(def, t.pos, ErrorCode.UNKNOWN_PARAMETER, "unknown type parameter " + SchemaText.quote(t.name));
          }
          add(Kind.PARAM, t.pos).to = p;
        }
        case NAME -> named(t);
        case RECORD -> {
          List<Member> own = new ArrayList<>(t.fields.size());
          for (SchemaSyntax.FieldDef f : t.fields) {
            int[] type = {type(f.ty)};
            int name = names.add(f.key);
            own.add(new Member(f.pos, name, names.text(name), f.optional, type, SchemaSyntax.deprecated(f.attrs), -1));
          }
          members(t, own, Kind.RECORD);
        }
        case VARIANT -> {
          List<Member> own = new ArrayList<>(t.cases.size());
          for (SchemaSyntax.CaseDef c : t.cases) {
            int[] args = types(c.payload);
            int name = names.add(c.tag);
            own.add(new Member(c.pos, name, names.text(name), false, args, SchemaSyntax.deprecated(c.attrs), -1));
          }
          members(t, own, Kind.VARIANT);
        }
      }
      return nodes.size() - 1;
    }

    private void named(Ty t) {
      Integer takes = SchemaSyntax.PRELUDE.get(t.name);
      if (takes != null) {
        // Arity first, then where it is: `{ e: Stream }` is wrong-arity.
        arity(t, takes);
        if (t.name.equals("Stream")) {
          throw fail(def, t.pos, ErrorCode.MISPLACED_STREAM, "Stream is only allowed as the whole type of a definition");
        }
        int[] args = types(t.args);
        add(SchemaTypes.PRELUDE.get(t.name), t.pos).parts = args;
        return;
      }
      int to = unit.find(t.name);
      if (to < 0) {
        if (!unit.time(t.name)) {
          throw fail(def, t.pos, ErrorCode.UNKNOWN_TYPE, SchemaSyntax.unknownType(t.name));
        }
        arity(t, 0);
        add(Kind.TIME, t.pos).time = t.name;
        return;
      }
      Def callee = defs.get(to);
      arity(t, callee.type.params.size());
      if (callee.stream) {
        throw fail(def, t.pos, ErrorCode.MISPLACED_STREAM,
            shown(to) + " is a Stream; a stream can only be the whole file, not part of a type");
      }
      int[] args = types(t.args);
      used(to, t.pos);
      Node n = add(Kind.REF, t.pos);
      n.to = to;
      n.parts = args;
    }

    /** A record or variant with its own members, its spreads at their places. */
    private void members(Ty t, List<Member> own, Kind kind) {
      Member[] all = new Member[own.size() + t.spreads.size()];
      int spread = 0;
      for (int i = 0; i <= own.size(); i++) {
        for (; spread < t.spreads.size() && t.spreads.get(spread).at() == i; spread++) {
          all[i + spread] = spread(t.spreads.get(spread), kind);
        }
        if (i < own.size()) {
          all[i + spread] = own.get(i);
        }
      }
      Node n = add(kind, t.pos);
      n.members = all;
      n.closed = t.closed;
    }

    private Member spread(SchemaSyntax.SpreadDef s, Kind want) {
      String name = SchemaText.quote(s.name());
      int to = unit.find(s.name());
      if (to < 0) {
        // A standard or prelude type is known, just not a record or variant to spread.
        if (unit.time(s.name()) || SchemaSyntax.PRELUDE.containsKey(s.name())) {
          throw notSpread(def, s.pos(), name, want);
        }
        throw fail(def, s.pos(), ErrorCode.UNKNOWN_TYPE, SchemaSyntax.unknownType(s.name()));
      }
      Def callee = defs.get(to);
      if (callee.generic()) {
        throw fail(def, s.pos(), ErrorCode.INVALID_SPREAD,
            name + " has parameters; only a type without parameters can be spread");
      }
      if (callee.stream) {
        throw fail(def, s.pos(), ErrorCode.INVALID_SPREAD, name + " is a Stream and can't be spread");
      }
      used(to, s.pos());
      return new Member(s.pos(), -1, null, false, NONE, null, to);
    }

    /** Warns of a use of a deprecated type outside deprecated types (spec §14). */
    private void used(int to, int pos) {
      String why = defs.get(to).deprecated;
      if (why != null && !d.standard && d.deprecated == null) {
        warnings.add(d.unit, pos, ErrorCode.DEPRECATED,
            () -> shown(to) + " is deprecated" + (why.isEmpty() ? "" : ": " + why));
      }
    }
  }

  private Fail notSpread(int def, int pos, String name, Kind want) {
    return fail(def, pos, ErrorCode.INVALID_SPREAD,
        name + " is not a " + (want == Kind.RECORD ? "record" : "variant") + ", so it can't be spread here");
  }

  // ── Where names lead ──

  /**
   * Finds where the names from each node end ({@code secrets}: through {@code Secret}s too, which are
   * counted). A name's end is that of its definition's type or, where that is a parameter, that of
   * the argument given for it. A node that leads back to itself is recursion that consumes no input
   * (§9.9): {@code type Q a = Q a}, used or not. Each node is looked at once, whatever chain it is in.
   */
  private void follow(boolean secrets) {
    byte[] state = new byte[nodes.size()]; // 0 new, 1 on the stack, 2 done
    int[] stack = new int[nodes.size()];
    for (int start = 0; start < state.length; start++) {
      if (state[start] != 0) {
        continue;
      }
      int top = 0;
      stack[0] = start;
      state[start] = 1;
      while (top >= 0) {
        meter.step(1);
        int needs = follow(nodes.get(stack[top]), secrets, state);
        if (needs < 0) {
          state[stack[top--]] = 2;
        } else if (state[needs] == 1) {
          int def = nodes.get(needs).def;
          throw fail(def, ErrorCode.UNGUARDED_RECURSION, "type " + shown(def)
              + " refers to itself without a record, array or variant in between");
        } else {
          state[needs] = 1;
          stack[++top] = needs;
        }
      }
    }
  }

  /** Sets the end of a node; or gives the node whose end it needs first, else -1. */
  private int follow(Node n, boolean secrets, byte[] state) {
    if (n.kind == Kind.PARAM) {
      n.endParam = n.to;
      n.secretsParam = n.to;
    } else if (n.kind == Kind.SECRET && secrets) {
      if (state[n.parts[0]] != 2) {
        return n.parts[0];
      }
      Node inner = nodes.get(n.parts[0]);
      n.secrets = secrets(inner.secrets, 1);
      n.secretsParam = inner.secretsParam;
    } else if (n.kind == Kind.REF) {
      int root = defs.get(n.to).root;
      if (state[root] != 2) {
        return root;
      }
      Node r = nodes.get(root);
      int param = secrets ? r.secretsParam : r.endParam;
      if (param >= 0 && state[n.parts[param]] != 2) {
        return n.parts[param];
      }
      Node given = param >= 0 ? nodes.get(n.parts[param]) : r;
      if (secrets) {
        n.secrets = param >= 0 ? secrets(r.secrets, given.secrets) : r.secrets;
        n.secretsParam = param >= 0 ? given.secretsParam : -1;
      } else {
        n.end = given.end;
        n.endParam = given.endParam;
      }
    }
    return -1;
  }

  /** The most {@code Secret}s that may stand directly around one another (spec §14). */
  static final int MAX_SECRETS = 4;

  /** The sum of two counts of Secrets, saturating above {@link #MAX_SECRETS}: generic types can double it at each name. */
  static int secrets(int a, int b) {
    return Math.min(MAX_SECRETS + 1, a + b);
  }

  /** Whether the one argument {@code n} of a case makes it a record case (spec §15), decided where it is written. */
  boolean isRecord(int n) {
    Node node = nodes.get(n);
    return node.endParam < 0 && nodes.get(node.end).kind == Kind.RECORD;
  }

  // ── §9.10: the expansive-cycle rule ──

  /** An argument other than a bare parameter that parameters flow into: from its vertex to the parameter it is for. */
  private record Expanding(int from, int to, Node at) {}

  /**
   * §9.10: draws an edge from each parameter {@code a} of a definition A that occurs in the argument
   * tᵢ of a reference {@code B t₁ … tₙ} in it to the i-th parameter of B, expanding unless tᵢ is
   * {@code a} itself; an expanding edge on a cycle could make instances that grow without bound. It
   * is drawn in linear time: an argument in which several parameters occur gets a vertex of its own
   * that they lead to.
   */
  private void growth() {
    int[] first = new int[defs.size()];
    List<Integer> owner = new ArrayList<>();
    List<List<Integer>> edges = new ArrayList<>();
    for (int d = 0; d < first.length; d++) {
      first[d] = owner.size();
      for (int i = defs.get(d).type.params.size(); i > 0; i--) {
        owner.add(d);
        edges.add(new ArrayList<>());
      }
    }
    int params = owner.size();
    if (params == 0) {
      return;
    }
    int[] flow = new int[nodes.size()]; // per node, the vertex the parameters in it lead to
    Arrays.fill(flow, -1);
    List<Expanding> expanding = new ArrayList<>();
    for (int d = 0; d < first.length; d++) {
      Def def = defs.get(d);
      at(d);
      for (int i = def.start; def.generic() && i < def.end; i++) {
        Node n = nodes.get(i);
        meter.step(1 + n.parts.length);
        if (n.kind == Kind.PARAM) {
          flow[i] = first[d] + n.to;
          continue;
        }
        for (int a = 0; n.kind == Kind.REF && a < n.parts.length; a++) {
          int from = flow[n.parts[a]];
          if (from >= 0) {
            int to = first[n.to] + a;
            edges.get(from).add(to);
            if (nodes.get(n.parts[a]).kind != Kind.PARAM) {
              expanding.add(new Expanding(from, to, n));
            }
          }
        }
        // One vertex for all the parameters inside it: the one they share, or a new one.
        int[] into = {-1, -1};
        int owns = d;
        inside(n, k -> {
          meter.step(1);
          int from = flow[k];
          if (from < 0 || from == into[0] && into[1] < 0) {
            return;
          }
          if (into[0] < 0) {
            into[0] = from;
            return;
          }
          if (into[1] < 0) {
            into[1] = edges.size();
            edges.add(new ArrayList<>());
            owner.add(owns);
            edges.get(into[0]).add(into[1]);
          }
          edges.get(from).add(into[1]);
        });
        flow[i] = into[1] >= 0 ? into[1] : into[0];
      }
    }
    int[] component = components(edges, meter);
    Expanding worst = null;
    for (Expanding e : expanding) {
      // The first as they are written: the outermost reference of a definition first.
      if (component[e.from] == component[e.to]
          && (worst == null || e.at.def == worst.at.def && e.at.pos < worst.at.pos)) {
        worst = e;
      }
    }
    if (worst != null) {
      throw fail(worst.at.def, worst.at.pos, ErrorCode.GROWING_RECURSION,
          growing(worst, first, owner, way(edges, component, worst.to, worst.from), params));
    }
  }

  /** The message for an expanding edge, whose target comes back to it by {@code way}. */
  private String growing(Expanding e, int[] first, List<Integer> owner, List<Integer> way, int params) {
    // The parameter that comes back: the last on the way, which ends in the vertex of the argument.
    int back = e.to;
    boolean itself = true;
    List<String> through = new ArrayList<>(List.of(shown(e.at.def)));
    int last = e.at.def;
    for (int v : way) {
      back = v < params ? v : back;
      int def = owner.get(v);
      itself &= def == e.at.def;
      if (def != last && through.size() <= 8) {
        through.add(through.size() == 8 ? "…" : shown(def));
      }
      last = def;
    }
    int def = owner.get(back);
    String param = SchemaText.quote(defs.get(def).type.params.get(back - first[def]));
    if (itself) {
      return shown(def) + " passes its parameter " + param
          + " to itself inside a bigger type: instances could grow without bound";
    }
    int to = owner.get(e.to);
    return shown(e.at.def) + " passes its parameter " + param + " to " + (to == e.at.def ? "itself" : shown(to))
        + " inside a bigger type, and it comes back (" + String.join(" → ", through)
        + "): instances could grow without bound";
  }

  /** A shortest way from one vertex to another of its component, both included. */
  private static List<Integer> way(List<List<Integer>> edges, int[] component, int from, int to) {
    int[] before = new int[edges.size()];
    Arrays.fill(before, -1);
    before[from] = from;
    ArrayDeque<Integer> queue = new ArrayDeque<>(List.of(from));
    while (before[to] < 0) {
      int v = queue.poll();
      for (int w : edges.get(v)) {
        if (before[w] < 0 && component[w] == component[to]) {
          before[w] = v;
          queue.add(w);
        }
      }
    }
    ArrayDeque<Integer> way = new ArrayDeque<>(List.of(to));
    while (way.getFirst() != from) {
      way.addFirst(before[way.getFirst()]);
    }
    return new ArrayList<>(way);
  }

  // ── Spreads ──

  /**
   * The definitions, each after those it spreads and those its names stand for. One that spreads
   * itself, at any depth and through any names, is {@code spread-cycle}.
   */
  private int[] order() {
    List<List<Integer>> edges = new ArrayList<>(defs.size());
    for (Def def : defs) {
      List<Integer> needs = new ArrayList<>();
      for (int i = def.start; i < def.end; i++) {
        Node n = nodes.get(i);
        for (int m = 0; n.members != null && m < n.members.length; m++) {
          if (n.members[m].spread >= 0) {
            needs.add(n.members[m].spread);
          }
        }
      }
      // The names it stands for: that of its type, then those of the argument that one passes through.
      Node n = nodes.get(def.root);
      while (n.kind == Kind.REF) {
        needs.add(n.to);
        int param = nodes.get(defs.get(n.to).root).endParam;
        if (param < 0) {
          break;
        }
        n = nodes.get(n.parts[param]);
      }
      edges.add(needs);
    }
    int[] component = components(edges, meter);
    int[] order = new int[defs.size()];
    Arrays.fill(order, -1);
    int cycle = Integer.MAX_VALUE;
    for (int d = 0; d < order.length; d++) {
      if (order[component[d]] >= 0) {
        cycle = Math.min(cycle, order[component[d]]);
      } else {
        order[component[d]] = d;
      }
      if (edges.get(d).contains(d)) {
        cycle = Math.min(cycle, d);
      }
    }
    if (cycle < Integer.MAX_VALUE) {
      throw fail(cycle, ErrorCode.SPREAD_CYCLE,
          "type " + shown(cycle) + " spreads itself (directly or through another type)");
    }
    return order;
  }

  /** Counts the members of each record and variant of a definition after its spreads, and its entries. */
  private void size(int d) {
    Def def = defs.get(d);
    at(d);
    def.size = def.end - def.start;
    for (int i = def.start; i < def.end; i++) {
      Node n = nodes.get(i);
      if (n.members == null) {
        continue;
      }
      meter.step(1 + n.members.length);
      // Those that bring a member or more, and after them the spreads that bring none.
      int filled = 0;
      for (int k = 0; k < n.members.length; k++) {
        Member m = n.members[k];
        String reserved = "_tag".equals(m.text) || "_args".equals(m.text) ? m.text : null;
        if (m.spread >= 0) {
          Node from = nodes.get(nodes.get(defs.get(m.spread).root).end);
          if (from.kind != n.kind || from.members == null || defs.get(from.def).standard) {
            throw notSpread(d, m.pos, shown(m.spread), n.kind);
          }
          if (from.size == 0) {
            continue;
          }
          n.size = LoadCost.plus(n.size, from.size);
          reserved = from.reserved;
        } else {
          n.size++;
        }
        n.reserved = n.reserved == null ? reserved : n.reserved;
        n.members[k] = n.members[filled];
        n.members[filled++] = m;
      }
      n.filled = filled;
      def.size = LoadCost.plus(def.size, n.size);
    }
  }

  /**
   * The strongly connected component of each vertex of a graph (Tarjan's algorithm, with a stack of
   * its own). An edge between two components leads to the smaller number.
   */
  static int[] components(List<List<Integer>> edges, LoadMeter meter) {
    int n = edges.size();
    for (List<Integer> e : edges) {
      meter.step(1 + e.size());
    }
    int[] index = new int[n];
    int[] low = new int[n];
    int[] component = new int[n];
    Arrays.fill(index, -1);
    Arrays.fill(component, -1);
    int[] stack = new int[n];
    int sp = 0;
    int[] work = new int[n];
    int[] next = new int[n];
    int visited = 0;
    int count = 0;
    for (int start = 0; start < n; start++) {
      if (index[start] >= 0) {
        continue;
      }
      int wp = 0;
      work[wp++] = start;
      index[start] = low[start] = visited++;
      stack[sp++] = start;
      while (wp > 0) {
        int v = work[wp - 1];
        if (next[v] < edges.get(v).size()) {
          int w = edges.get(v).get(next[v]++);
          if (index[w] < 0) {
            index[w] = low[w] = visited++;
            stack[sp++] = w;
            work[wp++] = w;
          } else if (component[w] < 0) {
            low[v] = Math.min(low[v], index[w]);
          }
          continue;
        }
        wp--;
        if (wp > 0) {
          low[work[wp - 1]] = Math.min(low[work[wp - 1]], low[v]);
        }
        if (low[v] == index[v]) {
          int w;
          do {
            w = stack[--sp];
            component[w] = count;
          } while (w != v);
          count++;
        }
      }
    }
    return component;
  }
}
