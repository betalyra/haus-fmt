package org.hausfmt;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.IdentityHashMap;
import java.util.List;
import java.util.Map;
import org.hausfmt.SchemaGraph.Def;
import org.hausfmt.SchemaGraph.Member;
import org.hausfmt.SchemaGraph.Node;
import org.hausfmt.SchemaTypes.CaseType;
import org.hausfmt.SchemaTypes.FieldType;
import org.hausfmt.SchemaTypes.Instance;
import org.hausfmt.SchemaTypes.Kind;
import org.hausfmt.SchemaTypes.Payload;
import org.hausfmt.SchemaTypes.RecordType;
import org.hausfmt.SchemaTypes.Typ;
import org.hausfmt.SchemaTypes.VariantType;

/**
 * From the types as they are written ({@link SchemaGraph}) to the types that values are decoded
 * with: the instances of every definition, their members after spreads, and where names lead (spec
 * §14, "The compiled schema").
 *
 * <p>An instance has the nodes of its definition again, the arguments in place of the parameters,
 * and pays for them before it is made. Its types refer to those of its arguments, and a member
 * copied by a spread to the types it has where it is written: nothing else is copied. Two arguments
 * are the same type when they are the same {@link Typ}: a type written in an argument is looked up
 * among those there are, by its parts.
 */
final class SchemaInstances {
  /**
   * What a type in an argument is: a node of a kind of its own or a definition, or the place where a
   * record or variant is written, with its parts, which are compared by identity.
   */
  private static final class Term {
    final Object of;
    final Typ[] parts;
    private final int hash;

    Term(Object of, Typ... parts) {
      this.of = of;
      this.parts = parts;
      int h = of instanceof Kind k ? k.ordinal() : System.identityHashCode(of);
      for (Typ p : parts) {
        h = 31 * h + System.identityHashCode(p);
      }
      this.hash = h;
    }

    @Override
    public int hashCode() {
      return hash;
    }

    @Override
    public boolean equals(Object o) {
      if (!(o instanceof Term t) || t.of != of || t.parts.length != parts.length) {
        return false;
      }
      for (int i = 0; i < parts.length; i++) {
        if (t.parts[i] != parts[i]) {
          return false;
        }
      }
      return true;
    }
  }

  private final SchemaGraph graph;
  /** What the schema's files cost, and what the standard modules' do, which doesn't count. */
  private final LoadCost cost;
  private final LoadCost standard;
  private final LoadMeter meter;

  /** The instance of each definition by its number (its template, if it is generic), then those of generic types. */
  private final List<Instance> instances = new ArrayList<>();

  // Per node: whether it stands in an argument of a definition, not below a record or variant there;
  // and for a record or variant that does, the parameters that occur in it, each once.
  private final boolean[] inArgument;
  private final int[][] occurs;

  private final Map<Term, Instance> applied = new HashMap<>();
  private final Map<Term, Typ> terms = new HashMap<>();
  private final Map<Object, Typ> plain = new HashMap<>(); // prelude and std/time types, by kind or name
  /** Per type in an argument, how many Secrets stand directly around one another at its top. */
  private final Map<Typ, Integer> secrets = new IdentityHashMap<>();
  /** Per key or tag, the number of the record or variant it was last seen in. */
  private final int[] seen;
  private int shapes;

  SchemaInstances(SchemaGraph graph, LoadCost cost, LoadCost standard, LoadMeter meter) {
    this.graph = graph;
    this.cost = cost;
    this.standard = standard;
    this.meter = meter;
    this.seen = new int[graph.names.size()];
    this.inArgument = new boolean[graph.nodes.size()];
    this.occurs = new int[inArgument.length][];
  }

  /** Makes every instance of the schema: that of definition {@code d} is the d-th. */
  List<Instance> make() {
    for (int d = 0; d < graph.defs.size(); d++) {
      pay(d, d, graph.defs.get(d).type.pos);
    }
    arguments();
    for (int d = 0; d < graph.defs.size(); d++) {
      List<String> params = graph.defs.get(d).type.params;
      Typ[] args = new Typ[params.size()];
      for (int i = 0; i < args.length; i++) {
        args[i] = Typ.named(Kind.PARAM, params.get(i));
      }
      instance(d, args);
    }
    // Each after the types it spreads, whose members it copies.
    for (int d : graph.order) {
      make(instances.get(d));
      if (!graph.defs.get(d).generic()) {
        lead(instances.get(d));
      }
    }
    for (int i = graph.defs.size(); i < instances.size(); i++) {
      make(instances.get(i));
    }
    for (int i = 0; i < instances.size(); i++) {
      lead(instances.get(i));
    }
    return instances;
  }

  /** Pays the entries of definition {@code d}, for what is at {@code pos} of definition {@code at}. */
  private void pay(int d, int at, int pos) {
    Def def = graph.defs.get(d);
    LoadCost of = def.standard ? standard : cost;
    of.enter(def.type, def.type.name, LoadCost.times(def.paid, LoadCost.ENTRY));
    of.add(def.size, 0, graph.defs.get(at).unit, pos);
    def.paid += def.size;
  }

  /** Finds the nodes in arguments, and the parameters of the records and variants among them. */
  private void arguments() {
    List<Node> nodes = graph.nodes;
    // From the whole to its parts, which come before it.
    for (int i = nodes.size() - 1; i >= 0; i--) {
      Node n = nodes.get(i);
      if (n.kind == Kind.REF || inArgument[i]) {
        for (int p : n.parts) {
          inArgument[p] = true;
        }
      }
    }
    int[] first = new int[nodes.size()]; // where the nodes of each expression start: they are one run
    int[] lastIn = new int[nodes.size()];
    for (int i = 0; i < first.length; i++) {
      int[] start = {i};
      SchemaGraph.inside(nodes.get(i), k -> start[0] = Math.min(start[0], first[k]));
      first[i] = start[0];
      if (nodes.get(i).members != null && inArgument[i] && graph.defs.get(nodes.get(i).def).generic()) {
        meter.step(i - first[i]);
        int[] found = new int[i - first[i]];
        int count = 0;
        for (int k = first[i]; k < i; k++) {
          Node p = nodes.get(k);
          if (p.kind == Kind.PARAM && lastIn[p.to] != i + 1) {
            lastIn[p.to] = i + 1;
            found[count++] = p.to;
          }
        }
        occurs[i] = Arrays.copyOf(found, count);
      }
    }
  }

  /** A new instance of definition {@code d}, whose body is made later. */
  private Instance instance(int d, Typ[] args) {
    Def def = graph.defs.get(d);
    Instance inst = new Instance(def.type.name, def.id, d, args);
    inst.stream = def.stream;
    instances.add(inst);
    return inst;
  }

  private Typ plain(Kind kind, String name) {
    return plain.computeIfAbsent(name == null ? kind : name, k -> name == null ? new Typ(kind) : Typ.named(kind, name));
  }

  /** Makes the body of an instance: a type for each node of its definition, in order. */
  private void make(Instance inst) {
    if (inst.body != inst.ref) {
      return;
    }
    Def def = graph.defs.get(inst.def);
    // A template: nothing is decoded with it, so it applies no generic types.
    boolean template = def.generic() && instances.get(inst.def) == inst;
    graph.at(inst.def);
    meter.step(1 + inst.args.length);
    Typ[] types = new Typ[def.end - def.start];
    for (int i = 0; i < types.length; i++) {
      int at = def.start + i;
      Node n = graph.nodes.get(at);
      meter.step(1 + n.parts.length + (occurs[at] == null ? 0 : occurs[at].length));
      boolean argument = inArgument[at];
      Typ[] parts = new Typ[n.parts.length];
      for (int p = 0; p < parts.length; p++) {
        parts[p] = types[n.parts[p] - def.start];
      }
      Typ t = switch (n.kind) {
        case PARAM -> inst.args[n.to];
        case TIME -> plain(Kind.TIME, n.time);
        case ARRAY, MAP, MAYBE, SECRET -> argument
            ? terms.computeIfAbsent(new Term(n.kind, parts), k -> Typ.of(n.kind, parts[0]))
            : Typ.of(n.kind, parts[0]);
        case REF -> parts.length == 0 ? instances.get(n.to).ref
            : template ? Typ.named(Kind.PARAM, graph.defs.get(n.to).type.name) : apply(n, parts).ref;
        case RECORD, VARIANT -> {
          if (!argument || template) {
            yield n.members == null ? result(parts) : shape(n, types, def.start);
          }
          Term term;
          if (n.members == null) {
            term = new Term(n.kind, parts);
          } else {
            int[] params = occurs[at] == null ? new int[0] : occurs[at];
            Typ[] stand = new Typ[params.length];
            for (int p = 0; p < params.length; p++) {
              stand[p] = inst.args[params[p]];
            }
            term = new Term(n, stand);
          }
          Typ known = terms.get(term);
          if (known == null) {
            known = n.members == null ? result(parts) : shape(n, types, def.start);
            terms.put(term, known);
          }
          yield known;
        }
        default -> plain(n.kind, null);
      };
      if (!template) {
        countSecrets(n, inst, t, argument);
      }
      types[i] = t;
    }
    inst.body = types[def.root - def.start];
  }

  /** The instance of a generic type applied to arguments: the one there is, or a new one, paid for first. */
  private Instance apply(Node n, Typ[] args) {
    Term term = new Term(graph.defs.get(n.to), args);
    Instance known = applied.get(term);
    if (known == null) {
      pay(n.to, n.def, n.pos);
      known = instance(n.to, args);
      applied.put(term, known);
    }
    return known;
  }

  /**
   * Checks that at most {@link SchemaGraph#MAX_SECRETS} Secrets stand directly around one another from a node
   * on, through names and the argument that a parameter stands for.
   */
  private void countSecrets(Node n, Instance inst, Typ t, boolean argument) {
    int given = n.secretsParam < 0 ? 0 : secrets.getOrDefault(inst.args[n.secretsParam], 0);
    int count = SchemaGraph.secrets(n.secrets, given);
    if (count > SchemaGraph.MAX_SECRETS) {
      throw graph.fail(n.def, ErrorCode.TYPE_TOO_DEEP,
          "more than " + SchemaGraph.MAX_SECRETS + " Secrets directly around one another");
    }
    if (count > 0 && argument) {
      secrets.put(t, count);
    }
  }

  /** {@code Result e a}: {@code closed < Err e | Ok a >}. */
  private Typ result(Typ[] parts) {
    Typ t = new Typ(Kind.VARIANT);
    t.vrt = new VariantType(false, new CaseType[] {
        new CaseType("Err", -1, Payload.POSITIONAL, null, null, new Typ[] {parts[0]}, null),
        new CaseType("Ok", -1, Payload.POSITIONAL, null, null, new Typ[] {parts[1]}, null)}, graph.names);
    return t;
  }

  /**
   * The record or variant at a node, its spreads copied in; {@code types} are those of the nodes from
   * {@code start} on. A key or tag that is there twice, also one copied in, is an error.
   */
  private Typ shape(Node n, Typ[] types, int start) {
    shapes++;
    meter.step(n.filled + n.size);
    boolean record = n.kind == Kind.RECORD;
    Object[] all = record ? new FieldType[(int) n.size] : new CaseType[(int) n.size];
    int count = 0;
    for (int k = 0; k < n.filled; k++) {
      Member m = n.members[k];
      int from = count;
      if (m.spread >= 0) {
        // The spread types are made already: they come before in the order.
        Typ copied = instances.get(m.spread).head.body;
        Object[] members = record ? copied.rec.fields : copied.vrt.cases;
        System.arraycopy(members, 0, all, count, members.length);
        count += members.length;
      } else if (record) {
        all[count++] = new FieldType(m.text, m.name, m.optional, types[m.parts[0] - start], m.deprecated);
      } else {
        all[count++] = caseOf(m, types, start);
      }
      for (int i = from; i < count; i++) {
        int name = record ? ((FieldType) all[i]).name() : ((CaseType) all[i]).name;
        if (seen[name] == shapes) {
          throw graph.fail(n.def, m.pos, record ? ErrorCode.DUPLICATE_FIELD : ErrorCode.DUPLICATE_TAG,
              record ? "duplicate field " + SchemaText.quoteKey(graph.names.text(name))
                  : "duplicate tag " + SchemaText.quote(graph.names.text(name)));
        }
        seen[name] = shapes;
      }
    }
    Typ t = new Typ(n.kind);
    if (record) {
      t.rec = new RecordType(n.closed, (FieldType[]) all, graph.names);
    } else {
      t.vrt = new VariantType(!n.closed, (CaseType[]) all, graph.names);
    }
    return t;
  }

  private CaseType caseOf(Member m, Typ[] types, int start) {
    if (m.parts.length == 0) {
      return new CaseType(m.text, m.name, Payload.NONE, null, null, null, m.deprecated);
    }
    meter.step(m.parts.length);
    Typ[] items = new Typ[m.parts.length];
    for (int i = 0; i < items.length; i++) {
      items[i] = types[m.parts[i] - start];
    }
    if (items.length > 1 || !graph.isRecord(m.parts[0])) {
      return new CaseType(m.text, m.name, Payload.POSITIONAL, null, null, items, m.deprecated);
    }
    // A record case, written inline or by name.
    return items[0].kind == Kind.RECORD
        ? new CaseType(m.text, m.name, Payload.RECORD, items[0].rec, null, items, m.deprecated)
        : new CaseType(m.text, m.name, Payload.NAMED, null, items[0], items, m.deprecated);
  }

  /** Finds where the names of an instance lead: each hop is taken once, whatever chains it is in. */
  private void lead(Instance inst) {
    List<Instance> way = new ArrayList<>();
    Instance at = inst;
    while (at.head == null) {
      meter.step(1);
      make(at);
      if (at.body.kind == Kind.REF && at.body != at.ref) {
        way.add(at);
        at = at.body.inst;
      } else {
        at.head = at;
      }
    }
    for (Instance i : way) {
      i.head = at.head;
    }
  }

  // ── Schema-based JSON (spec §16.3) ──

  /**
   * Decides, for every Maybe, whether its JSON writes None as null: when its item's JSON can't be
   * null, and it doesn't reach itself through Maybe, Secret and names only. So a chain of Maybes that
   * ends in another type alternates from its end, and one that ends in a cycle has null nowhere on it.
   */
  void markJsonNull(List<Typ> types) {
    Map<Typ, Integer> state = new IdentityHashMap<>(); // 1: on the way, 2: decided
    for (Typ start : types) {
      List<Typ> way = new ArrayList<>();
      Typ t = start.kind == Kind.MAYBE ? start : null;
      while (t != null && !state.containsKey(t)) {
        meter.step(1);
        state.put(t, 1);
        way.add(t);
        t = maybeInside(t.elem);
      }
      int decided = way.size();
      if (t != null && state.get(t) == 1) {
        decided = way.indexOf(t); // from here on, a cycle
      }
      for (int i = way.size() - 1; i >= 0; i--) {
        Typ m = way.get(i);
        state.put(m, 2);
        if (i < decided) {
          Typ next = i + 1 < way.size() ? way.get(i + 1) : t;
          m.jsonNull = next == null || !next.jsonNull;
        }
      }
    }
  }

  /** The Maybe that a type is, through names and Secrets (at most 4 of them stand together); null if none. */
  private static Typ maybeInside(Typ t) {
    Typ x = t.resolve();
    while (x.kind == Kind.SECRET) {
      x = x.elem.resolve();
    }
    return x.kind == Kind.MAYBE ? x : null;
  }

  // ── Types that hold a secret (spec §15) ──

  /**
   * Marks the types a Secret stands in, from the Secrets outwards: each type, and the arguments of
   * each case, which copies of the case share, is looked at once.
   */
  void markSecrets(List<Typ> types) {
    if (types.stream().noneMatch(t -> t.kind == Kind.SECRET)) {
      return;
    }
    Map<Object, List<Object>> around = new IdentityHashMap<>();
    Map<Object, Boolean> reached = new IdentityHashMap<>();
    for (Typ t : types) {
      meter.step(2 * turns(t)); // and once more from its parts to it
      switch (t.kind) {
        case ARRAY, MAP, MAYBE, SECRET -> standsIn(t.elem, t, around);
        case RECORD -> {
          for (FieldType f : t.rec.fields) {
            standsIn(f.typ(), t, around);
          }
        }
        case VARIANT -> {
          for (CaseType c : t.vrt.cases) {
            if (c.payload == Payload.NONE) {
              continue;
            }
            around.computeIfAbsent(c.items, k -> new ArrayList<>()).add(t);
            if (reached.putIfAbsent(c.items, false) == null) {
              meter.step(2 * c.items.length);
              for (Typ x : c.items) {
                standsIn(x, c.items, around);
              }
            }
          }
        }
        default -> { }
      }
    }
    ArrayDeque<Object> next = new ArrayDeque<>();
    for (Typ t : types) {
      if (t.kind == Kind.SECRET) {
        next.add(t);
      }
    }
    while (!next.isEmpty()) {
      Object x = next.poll();
      if (Boolean.TRUE.equals(reached.put(x, true))) {
        continue;
      }
      if (x instanceof Typ t) {
        t.secretInside = true;
      }
      next.addAll(around.getOrDefault(x, List.of()));
    }
  }

  private static void standsIn(Typ part, Object whole, Map<Object, List<Object>> around) {
    around.computeIfAbsent(part.resolve(), k -> new ArrayList<>()).add(whole);
  }

  /** How many members a pass over a type goes through, and the type. */
  private static int turns(Typ t) {
    return 1 + (t.kind == Kind.RECORD ? t.rec.fields.length : t.kind == Kind.VARIANT ? t.vrt.cases.length : 0);
  }

  // ── Types without a value (spec §14) ──

  /** The types that instances reach, each once: a visit of their bodies, with a list. Copies of a case share its arguments. */
  List<Typ> types() {
    Map<Object, Boolean> found = new IdentityHashMap<>();
    List<Typ> out = new ArrayList<>();
    for (Instance i : instances) {
      if (i.args.length == 0 || instances.get(i.def) != i) {
        reach(i.body, found, out);
      }
    }
    for (int i = 0; i < out.size(); i++) {
      Typ t = out.get(i);
      meter.step(turns(t));
      switch (t.kind) {
        case ARRAY, MAP, MAYBE, SECRET -> reach(t.elem, found, out);
        case RECORD -> {
          for (FieldType f : t.rec.fields) {
            reach(f.typ(), found, out);
          }
        }
        case VARIANT -> {
          for (CaseType c : t.vrt.cases) {
            if (c.payload != Payload.NONE && found.putIfAbsent(c.items, true) == null) {
              meter.step(c.items.length);
              for (Typ x : c.items) {
                reach(x, found, out);
              }
            }
          }
        }
        default -> { }
      }
    }
    return out;
  }

  private static void reach(Typ t, Map<Object, Boolean> found, List<Typ> out) {
    if (found.putIfAbsent(t, true) == null) {
      out.add(t);
    }
  }

  /** A type, or the arguments of a case, waiting for others to have a value. */
  private static final class Vertex {
    /** How many more must have a value before it has one. */
    int waits;
    boolean has;
    final int number;
    final List<Vertex> waiting = new ArrayList<>();
    final List<Integer> leads = new ArrayList<>();

    Vertex(int number) {
      this.number = number;
    }

    void needs(Vertex other) {
      waits++;
      other.waiting.add(this);
      leads.add(other.number);
    }
  }

  /**
   * The definitions without a value that lead back to themselves, looked at in the definitions
   * without parameters and the instances, each once. A least fixed point: each type waits for as many
   * others as it needs a value of, and has one when the last of them does. The arguments of a case
   * that spreads copied are looked at once.
   */
  List<Integer> uninhabited(List<Typ> types) {
    Map<Object, Vertex> of = new IdentityHashMap<>();
    List<Vertex> all = new ArrayList<>();
    for (Typ t : types) {
      vertex(t, of, all);
    }
    ArrayDeque<Vertex> have = new ArrayDeque<>();
    for (Typ t : types) {
      Vertex v = of.get(t);
      meter.step(2 * turns(t)); // and once more from what it waits for
      switch (t.kind) {
        case REF -> v.needs(of.get(t.inst.body));
        case SECRET -> v.needs(of.get(t.elem));
        case ARRAY, MAP, MAYBE -> v.leads.add(of.get(t.elem).number);
        case RECORD -> {
          for (FieldType f : t.rec.fields) {
            if (f.optional()) {
              v.leads.add(of.get(f.typ()).number);
            } else {
              v.needs(of.get(f.typ()));
            }
          }
        }
        case VARIANT -> {
          for (CaseType c : t.vrt.cases) {
            if (c.payload != Payload.NONE) {
              Vertex args = of.get(c.items);
              if (args == null) {
                args = vertex(c.items, of, all);
                meter.step(2 * c.items.length);
                for (Typ x : c.items) {
                  args.needs(of.get(x));
                }
              }
              v.needs(args);
            } else {
              have.add(v);
            }
          }
          v.waits = Math.min(v.waits, 1); // a value of any case
          if (t.vrt.open) {
            have.add(v);
          } else if (t.vrt.cases.length == 0) {
            v.waits = 1;
          }
        }
        default -> { }
      }
      if (v.waits == 0) {
        have.add(v);
      }
    }
    while (!have.isEmpty()) {
      Vertex v = have.poll();
      if (v.has) {
        continue;
      }
      v.has = true;
      for (Vertex w : v.waiting) {
        if (--w.waits == 0) {
          have.add(w);
        }
      }
    }
    List<Instance> empty = new ArrayList<>();
    for (Instance i : instances) {
      Vertex v = of.get(i.body);
      if ((i.args.length == 0 || instances.get(i.def) != i) && !v.has) {
        empty.add(i);
      }
    }
    if (empty.isEmpty()) {
      return List.of();
    }
    List<List<Integer>> edges = new ArrayList<>(all.size());
    for (Vertex v : all) {
      edges.add(v.leads);
    }
    int[] component = SchemaGraph.components(edges, meter);
    int[] size = new int[component.length];
    for (int c : component) {
      size[c]++;
    }
    boolean[] told = new boolean[graph.defs.size()];
    List<Integer> out = new ArrayList<>();
    for (Instance i : empty) {
      // A reference to it is on a cycle: one that leads into another type's cycle, as an alias of it does, isn't.
      Vertex v = of.get(i.ref);
      if (v != null && size[component[v.number]] > 1 && !told[i.def]) {
        told[i.def] = true;
        out.add(i.def);
      }
    }
    return out;
  }

  private static Vertex vertex(Object key, Map<Object, Vertex> of, List<Vertex> all) {
    return of.computeIfAbsent(key, k -> {
      Vertex v = new Vertex(all.size());
      all.add(v);
      return v;
    });
  }
}
