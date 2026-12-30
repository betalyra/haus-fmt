package org.hausfmt;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import org.hausfmt.SchemaGraph.Def;
import org.hausfmt.SchemaGraph.Member;
import org.hausfmt.SchemaGraph.Node;
import org.hausfmt.SchemaSyntax.Fail;
import org.hausfmt.SchemaSyntax.TypeDef;
import org.hausfmt.SchemaTypes.CaseType;
import org.hausfmt.SchemaTypes.FieldType;
import org.hausfmt.SchemaTypes.Instance;
import org.hausfmt.SchemaTypes.Kind;
import org.hausfmt.SchemaTypes.Payload;
import org.hausfmt.SchemaTypes.RecordType;
import org.hausfmt.SchemaTypes.Typ;

/**
 * A schema file with its imports, compiled: names looked up, the types as written ({@link
 * SchemaGraph}) made into those that values are decoded with ({@link SchemaInstances}), every rule
 * of spec §14 checked, and the rules of the rule language loaded ({@link RuleCheck}). All of it is
 * paid from one budget ({@link LoadCost}) before the work.
 */
final class SchemaLoader {
  /** Where a file was first imported: the importing file, the import's offset there, the module as written. */
  private record Origin(int unit, int pos, String label) {}

  /** One schema file: the root, or one it imports. */
  private static final class Unit implements SchemaGraph.Unit {
    final String text;
    final SchemaSyntax.File file;
    final String path; // its real path; null for a schema given as text
    final String id;
    final Origin origin;
    final boolean standard;
    final Map<String, Integer> own = new HashMap<>(); // its own definitions: what other files can import
    final Map<String, DefRef> scope = new HashMap<>(); // every named type in scope
    final Set<String> time = new HashSet<>(); // the types imported from std/time, built in
    /** Its imports are being followed: one that names it again is a cycle. */
    boolean loading = true;
    /** The number of its first definition. */
    int first;

    Unit(String text, SchemaSyntax.File file, String path, String id, Origin origin, boolean standard) {
      this.text = text;
      this.file = file;
      this.path = path;
      this.id = id;
      this.origin = origin;
      this.standard = standard;
      for (int i = 0; i < file.types.size(); i++) {
        own.putIfAbsent(file.types.get(i).name, i);
      }
    }

    @Override
    public List<TypeDef> types() {
      return file.types;
    }

    @Override
    public String id() {
      return id;
    }

    @Override
    public boolean standard() {
      return standard;
    }

    @Override
    public int find(String name) {
      DefRef at = scope.get(name);
      return at == null ? -1 : at.unit.first + at.place;
    }

    @Override
    public boolean time(String name) {
      return time.contains(name);
    }
  }

  /** A type of a file, by its place among the file's types. */
  private record DefRef(Unit unit, int place) {}

  /** A package a schema reaches: one per name. */
  private record Reached(String path, SchemaFiles.FoundPackage pkg, String text) {}

  /**
   * Imports being followed, on a list of its own, so that a chain of files takes no stack: those of
   * file {@code unit}, or, with {@code copy} set, those of a copy at that path of the package {@code
   * unit}, whose errors are reported at {@code pos} of file {@code at}, for {@code label}.
   */
  private static final class Frame {
    final int unit;
    final String copy;
    final int at;
    final int pos;
    final String label;
    int next;

    Frame(int unit, String copy, int at, int pos, String label) {
      this.unit = unit;
      this.copy = copy;
      this.at = at;
      this.pos = pos;
      this.label = label;
    }
  }

  private final Sources opts;
  private final PackageRegistry packages;
  private final SchemaFiles files;
  private final List<Unit> units = new ArrayList<>();
  private final Map<String, Integer> byPath = new HashMap<>();
  private final Map<String, Reached> reached = new TreeMap<>();
  /** The files of the standard modules loaded from their texts, such as std/uuid, by module. */
  private final Map<String, Integer> stdUnits = new HashMap<>();
  private final ArrayDeque<Frame> frames = new ArrayDeque<>();
  private final Set<String> copies = new HashSet<>();
  private final SchemaWarnings warnings = new SchemaWarnings();
  private final LoadMeter meter;
  private final LoadCost cost;
  private final LoadCost standardCost;

  private SchemaLoader(Sources opts, SchemaFiles files, PackageRegistry packages, LoadMeter meter) {
    this.opts = opts;
    this.packages = packages;
    this.files = files;
    this.meter = meter;
    this.cost = new LoadCost(meter);
    this.standardCost = new LoadCost(meter);
  }

  /**
   * Compiles the sources with the packages they were given and the official ones: imports
   * resolved, every rule of spec §14 checked, the manifests of the packages reached checked, and
   * the rules of every file loaded checked and compiled. Reads no file.
   */
  static Schema compile(Sources src) {
    SchemaFiles files = SchemaFiles.replaying(src.root, src.shownEntry, src.relative, src.entryPackage, src.virtual);
    try {
      List<HausPackage> given = src.packages;
      if (src.entryPackage instanceof SchemaFiles.FoundPackage found) {
        // A package's schema.haus as the entry file is that package, one of the compile's (spec
        // §13.3, packages.identity.entry-package): a package given with its name and other files is
        // a second one, duplicate-package.
        // The packages given are compared without it first: they are given whatever is compiled.
        new PackageRegistry(src.packages, files, src.bytes);
        given = new ArrayList<>();
        given.add(HausPackage.entry(found, src.entry, src.text));
        given.addAll(src.packages);
      }
      PackageRegistry packages = new PackageRegistry(given, files, src.bytes);
      return new SchemaLoader(src, files, packages, new LoadMeter(LoadMeter.STEPS)).run(src.text, src.entry);
    } catch (HausException e) {
      throw files.inFile(e);
    }
  }

  /** A mistake of file {@code u}. */
  private static Fail failIn(int u, int pos, ErrorCode code, String msg) {
    return new Fail(u, pos, code, msg);
  }

  /**
   * A mistake in a file as an error of the root file: errors inside an imported file are reported
   * at the import, with their place in that file, each import of the chain first (spec §13.3).
   */
  private HausException lift(Fail f) {
    ArrayDeque<String> chain = new ArrayDeque<>();
    int unit = f.unit;
    int pos = f.pos;
    while (true) {
      Unit u = units.get(unit);
      int[] lc = SchemaSyntax.lineCol(u.text, pos);
      if (u.origin == null) {
        return new HausException(f.code, String.join("", chain) + f.msg, lc[0], lc[1], null, null, null);
      }
      chain.addFirst(imported(u.origin, lc));
      unit = u.origin.unit;
      pos = u.origin.pos;
    }
  }

  private static String imported(Origin o, int[] lc) {
    return SchemaText.module(o.label) + " (" + lc[0] + ":" + lc[1] + "): ";
  }

  private Schema run(String text, String path) {
    SchemaFiles.FoundPackage pkg = path != null ? files.packageOfFile(path) : null;
    String id = pkg != null ? pkg.manifest.id() : path != null ? appId(path) : TEXT_SCHEMA_ID;
    if (pkg != null) {
      pkg.manifest.checkReached();
      reached.put(pkg.manifest.name(), new Reached(path, pkg, text));
    }
    load(text, path, id, null, false);
    try {
      return new Schema(loaded(compileUnits()));
    } catch (Fail f) {
      throw lift(f);
    }
  }

  /**
   * Compiles one file by itself, for a rules runner (test-suite/rules/formats.md, Appendix A): its imports are not
   * resolved.
   *
   * @throws Fail for its first mistake
   */
  static Loaded alone(String text, SchemaSyntax.File file) {
    return alone(text, file, new LoadMeter(LoadMeter.STEPS));
  }

  /** {@link #alone(String, SchemaSyntax.File)}, its steps counted by {@code meter}. */
  static Loaded alone(String text, SchemaSyntax.File file, LoadMeter meter) {
    SchemaLoader l = new SchemaLoader(null, null, null, meter);
    l.units.add(new Unit(text, file, null, TEXT_SCHEMA_ID, null, false));
    l.ownTypes(0);
    return l.loaded(l.compileUnits());
  }

  // ── Files ──

  /** Loads a file and, one after the other, those its imports reach; each type in scope where it is imported. */
  private void load(String text, String path, String id, Origin from, boolean standard) {
    add(text, path, id, from, standard);
    while (!frames.isEmpty()) {
      Frame f = frames.peek();
      List<SchemaSyntax.ImportDecl> imports = units.get(f.unit).file.imports;
      if (f.next == imports.size()) {
        frames.pop();
        if (f.copy == null) {
          ownTypes(f.unit);
        }
        continue;
      }
      SchemaSyntax.ImportDecl imp = imports.get(f.next++);
      if (f.copy == null) {
        follow(f.unit, imp);
      } else if (imp.module.startsWith("@")) {
        // A copy of a package must reach the same packages from its own place (spec §13.3).
        importFrom(f.at, f.pos, imp.module, f.label + " (its copy in " + files.showDirOf(f.copy) + " imports " + imp.module
            + ")", f.copy);
      }
    }
  }

  /** Parses a file, whose imports are followed next. */
  private int add(String text, String path, String id, Origin from, boolean standard) {
    SchemaSyntax.File f;
    try {
      f = SchemaSyntax.parseFile(text);
    } catch (Fail e) {
      int[] lc = SchemaSyntax.lineCol(text, e.pos);
      if (from == null) {
        throw new HausException(e.code, e.msg, lc[0], lc[1], null, null, null);
      }
      throw lift(new Fail(from.unit, from.pos, e.code, imported(from, lc) + e.msg));
    }
    if (opts.withoutAttributes) {
      SchemaSyntax.withoutAttributes(f);
    }
    int u = units.size();
    if (path != null) {
      byPath.put(path, u);
    }
    units.add(new Unit(text, f, path, id, from, standard));
    frames.push(new Frame(u, null, u, 0, null));
    return u;
  }

  /** Puts the names of an import of file {@code u} in scope, whose file is loaded if it isn't yet. */
  private void follow(int u, SchemaSyntax.ImportDecl imp) {
    if (imp.module.startsWith("std/")) {
      String module = imp.module.substring(4);
      if (module.equals("money")) {
        throw lift(failIn(u, imp.pos, ErrorCode.UNKNOWN_MODULE, "std/money is no longer a standard module; it is the "
            + "package @haus-fmt/money: import @haus-fmt/money (…)"));
      }
      if (!StdModules.exists(module)) {
        throw lift(failIn(u, imp.pos, ErrorCode.UNKNOWN_MODULE, "unknown standard module "
            + SchemaText.quote(imp.module) + " (there are std/" + String.join(", std/", StdModules.NAMES) + ")"));
      }
      if (module.equals("time")) {
        // std/time's types are built in (spec §15): the decoder checks them with the module's rules.
        for (SchemaSyntax.NameAt n : imp.names) {
          if (!StdTime.isType(n.name())) {
            throw lift(failIn(u, n.pos(), ErrorCode.UNKNOWN_IMPORT, "std/time has no type " + SchemaText.quote(n.name())
                + " (it has " + String.join(", ", StdTime.TYPES) + ")"));
          }
          once(u, n);
          units.get(u).time.add(n.name());
        }
        return;
      }
      Integer loaded = stdUnits.get(module);
      if (loaded == null) {
        // Loaded once from its built-in text, with the ids std/uuid#Uuid; its rules are checked as any file's.
        loaded = add(StdModules.text(module), null, "std/" + module, new Origin(u, imp.pos, imp.module), true);
        stdUnits.put(module, loaded);
      }
      bringAll(u, imp, loaded);
      return;
    }
    boolean isModule = imp.module.startsWith("@") && imp.module.contains("/")
        || imp.module.startsWith("./") || imp.module.startsWith("../");
    if (!isModule) {
      throw lift(failIn(u, imp.pos, ErrorCode.UNKNOWN_MODULE, "unknown module " + SchemaText.quote(imp.module)
          + ": import std/…, a package @org/name or a file ./name"));
    }
    bringAll(u, imp, importFrom(u, imp.pos, imp.module, imp.module, units.get(u).path));
  }

  /** Puts the names the import {@code imp} of file {@code u} brings from file {@code dep} in scope. */
  private void bringAll(int u, SchemaSyntax.ImportDecl imp, int dep) {
    Unit from = units.get(dep);
    for (SchemaSyntax.NameAt n : imp.names) {
      Integer place = from.own.get(n.name());
      if (place == null) {
        List<String> has = from.file.types.stream().limit(8).map(t -> SchemaText.quote(t.name)).toList();
        String list = has.isEmpty() ? "" : " (it has " + String.join(", ", has)
            + (from.file.types.size() > 8 ? ", …)" : ")");
        throw lift(failIn(u, n.pos(), ErrorCode.UNKNOWN_IMPORT,
            SchemaText.module(imp.module) + " has no type " + SchemaText.quote(n.name()) + list));
      }
      once(u, n);
      units.get(u).scope.put(n.name(), new DefRef(from, place));
    }
  }

  /** Checks that a name imported by file {@code u} isn't in scope yet. */
  private void once(int u, SchemaSyntax.NameAt n) {
    if (units.get(u).scope.containsKey(n.name()) || units.get(u).time.contains(n.name())) {
      throw lift(failIn(u, n.pos(), ErrorCode.DUPLICATE_IMPORT, SchemaText.quote(n.name()) + " is imported twice"));
    }
  }

  /**
   * The file {@code module} names for the file at {@code from}, loaded if it isn't yet; errors are
   * reported at the offset {@code pos} of unit {@code u}, for the import {@code label}.
   */
  private int importFrom(int u, int pos, String module, String label, String from) {
    // @org/name@2: the package, and the major version wanted.
    String name = module;
    String wanted = null;
    if (module.startsWith("@")) {
      int i = module.lastIndexOf('@');
      if (i > 1 && i < module.length() - 1 && allDigits(module.substring(i + 1))) {
        name = module.substring(0, i);
        wanted = module.substring(i + 1);
      }
    }
    String shown = SchemaText.module(label);
    SchemaFiles.Source found;
    try {
      found = name.startsWith("@") ? packages.open(name) : files.openRelative(name, from);
    } catch (HausException e) {
      throw lift(failIn(u, pos, e.code(), "can't import " + shown + ": " + e.reason()));
    }
    if (wanted != null && found.pkg != null && !found.pkg.manifest.major().equals(wanted)) {
      throw lift(failIn(u, pos, ErrorCode.IMPORT_VERSION, shown + " wants major version " + SchemaText.quote(wanted)
          + ", but version " + SchemaText.quote(found.pkg.manifest.version()) + " was found"));
    }
    // One package per name (spec §13.3): copies with the same files, whose imports reach the same
    // packages, are one.
    String path = found.path;
    String copyPath = null;
    if (found.pkg != null) {
      Reached old = reached.get(found.pkg.manifest.name());
      if (old != null) {
        if (old.path.equals(found.path)) {
          path = old.path;
        } else if (old.pkg.manifestText.equals(found.pkg.manifestText) && old.text.equals(found.text)) {
          copyPath = found.path;
          path = old.path;
        } else {
          HausException e = files.duplicate(old.pkg, found.pkg);
          throw lift(failIn(u, pos, e.code(), "can't import " + shown + ": " + e.reason()));
        }
      }
    }
    Integer known = byPath.get(path);
    if (known != null && units.get(known).loading) {
      throw lift(failIn(u, pos, ErrorCode.IMPORT_CYCLE, "import cycle: " + shown + " imports this file again"));
    }
    boolean copied = known != null && copyPath != null && copies.add(copyPath);
    // The standard modules, built in, are none of the schema's files.
    int count = units.size() - stdUnits.size() + copies.size();
    if ((known == null || copied) && count > SchemaFiles.MAX_FILES - (copied ? 0 : 1)) {
      throw lift(failIn(u, pos, ErrorCode.TOO_MANY_FILES, "more than " + SchemaFiles.MAX_FILES + " schema files are imported"));
    }
    if (known != null) {
      if (copied) {
        frames.push(new Frame(known, copyPath, u, pos, label));
      }
      return known;
    }
    Origin o = new Origin(u, pos, label);
    if (found.pkg != null) {
      reached.put(found.pkg.manifest.name(), new Reached(path, found.pkg, found.text));
      return add(found.text, path, found.pkg.manifest.id(), o, false);
    }
    return add(found.text, path, appId(path), o, false);
  }

  private static boolean allDigits(String s) {
    for (int i = 0; i < s.length(); i++) {
      if (!SchemaSyntax.isDigit(s.charAt(i))) {
        return false;
      }
    }
    return !s.isEmpty();
  }

  /** Puts the file's own definitions in scope, once those of its imports are, unless a name is also imported. */
  private void ownTypes(int u) {
    Unit unit = units.get(u);
    unit.loading = false;
    for (TypeDef def : unit.file.types) {
      if (unit.scope.containsKey(def.name) || unit.time.contains(def.name)) {
        throw lift(failIn(u, def.pos, ErrorCode.DUPLICATE_TYPE, "type " + SchemaText.quote(def.name) + " is already imported"));
      }
    }
    unit.own.forEach((name, place) -> unit.scope.put(name, new DefRef(unit, place)));
  }

  // ── Compiling ──

  /** The types of the files loaded, and what they are made from. */
  private record Compiled(SchemaGraph graph, List<Instance> instances, Map<String, RuleCheck.Certificate> certificates) {}

  /** Compiles the types and the rules of every file, within one budget. */
  private Compiled compileUnits() {
    int first = 0;
    for (Unit u : units) {
      u.first = first;
      first += u.file.types.size();
      meter.allow(u.text.length());
    }
    SchemaGraph graph = new SchemaGraph(units, warnings, meter);
    graph.build();
    SchemaInstances maker = new SchemaInstances(graph, cost, standardCost, meter);
    List<Instance> instances = maker.make();
    meter.at(0, 0);
    List<Typ> types = maker.types();
    maker.markJsonNull(types);
    maker.markSecrets(types);
    warn(graph, instances, maker.uninhabited(types));
    return new Compiled(graph, instances, rules(graph, instances));
  }

  /**
   * Loads the rules of every file (spec/rules.md §8), the files it imports first: checked, then
   * compiled onto the instances of their types, whose values the decoder checks (§9). The steps that
   * several clauses take together for each character of an argument are summed last (§8.1, item 4).
   */
  private Map<String, RuleCheck.Certificate> rules(SchemaGraph graph, List<Instance> instances) {
    Map<String, RuleCheck.Certificate> all = new HashMap<>();
    RuleSteps steps = new RuleSteps();
    for (int u = units.size() - 1; u >= 0; u--) {
      Unit unit = units.get(u);
      if (!hasRules(unit.file)) {
        continue;
      }
      RuleCheck.Shapes shapes = new RuleCheck.Shapes() {
        @Override
        public long entries(TypeDef def) {
          return graph.defs.get(of(def).def).paid;
        }

        @Override
        public Instance of(TypeDef def) {
          return instances.get(unit.first + unit.own.get(def.name));
        }

        @Override
        public Instance direct(Instance type) {
          // A generic type's instances have the number of their definition.
          TypeDef def = graph.defs.get(type.def).type;
          return def.wrapped || def.ty.kind != SchemaSyntax.TyKind.VARIANT || !def.params.isEmpty() ? null : type;
        }
      };
      RuleCheck.Rules rules = RuleCheck.check(unit.file, u, shapes, unit.standard ? standardCost : cost, meter, steps);
      rules.byType().forEach((def, rule) -> shapes.of(def).typeRule = rule);
      rules.certificates().forEach((name, c) -> all.put(unit.id + "#" + name, c));
    }
    steps.sum(meter);
    return all;
  }

  /** What to point out about the schema's files (spec §14); a standard module is haus's own. */
  private void warn(SchemaGraph graph, List<Instance> instances, List<Integer> uninhabited) {
    for (int u = 0; u < units.size(); u++) {
      for (SchemaSyntax.Attribute a : units.get(u).standard ? List.<SchemaSyntax.Attribute>of() : units.get(u).file.unknownAttributes) {
        warnings.add(u, a.pos(), ErrorCode.UNKNOWN_ATTRIBUTE,
            () -> "unknown attribute @" + SchemaText.quote(a.name()) + ": this version of haus ignores it");
      }
    }
    for (Node n : graph.nodes) {
      Def def = graph.defs.get(n.def);
      if (n.members == null || def.standard) {
        continue;
      }
      meter.step(1 + n.members.length);
      for (Member m : n.members) {
        if (m.spread >= 0) {
          // A type with a rule, also through an alias of it.
          Instance head = instances.get(m.spread).head;
          if (graph.defs.get(head.def).type.rule != null) {
            warnings.add(def.unit, m.pos, ErrorCode.SPREAD_DROPS_RULE, () -> graph.shown(m.spread)
                + " has a rule, which a spread doesn't copy: a value that the rule rejects is accepted here; to keep the"
                + " rule, use " + graph.shown(m.spread) + " in a payload");
          }
        } else if (n.kind == Kind.VARIANT && m.parts.length == 1 && graph.isRecord(m.parts[0])) {
          String reserved = graph.nodes.get(graph.nodes.get(m.parts[0]).end).reserved;
          if (reserved != null) {
            warnings.add(def.unit, m.pos, ErrorCode.NO_JSON_FORM,
                () -> SchemaText.quote(m.text) + " has a field named " + reserved + ", so it has no schema-based JSON form");
          }
        }
      }
    }
    for (int d : uninhabited) {
      Def def = graph.defs.get(d);
      if (!def.standard) {
        warnings.add(def.unit, def.type.pos, ErrorCode.UNINHABITED_TYPE,
            () -> "no value has the type " + graph.shown(d) + ": each would hold another one, without end");
      }
    }
  }

  /** Whether a file has definitions of the rule language or a type with a rule. */
  static boolean hasRules(SchemaSyntax.File f) {
    return !f.ruleDefs.isEmpty() || f.types.stream().anyMatch(d -> d.rule != null);
  }

  /** The package value of a package reached: the registry's, or the entry file's own. */
  private HausPackage packageOf(String name, Reached r) {
    HausPackage p = packages.get(name);
    if (p != null && p.key.equals(r.path)) {
      return p;
    }
    return HausPackage.entry(r.pkg, r.path, r.text);
  }

  /** Builds the result for the root file, the first one loaded. */
  private Loaded loaded(Compiled c) {
    Unit root = units.get(0);
    List<SchemaDefinition> defs = new ArrayList<>();
    List<Instance> templates = new ArrayList<>();
    for (int place = 0; place < root.file.types.size(); place++) {
      add(defs, templates, c, new DefRef(root, place));
    }
    int own = defs.size();
    for (DefRef at : new TreeMap<>(root.scope).values()) {
      if (at.unit != root) {
        add(defs, templates, c, at);
      }
    }
    List<HausPackage> pkgs = new ArrayList<>();
    for (Map.Entry<String, Reached> e : reached.entrySet()) {
      pkgs.add(packageOf(e.getKey(), e.getValue()));
    }
    // For unused-codec (spec §13.4), and for the types that can't have a codec (packages.md §7).
    Map<String, String> ids = new HashMap<>();
    for (int d = 0; d < c.graph.defs.size(); d++) {
      Def def = c.graph.defs.get(d);
      String why = "";
      if (def.generic()) {
        why = c.graph.shown(d) + " is generic: a codec is for a named type without parameters";
      } else if (def.stream) {
        why = c.graph.shown(d) + " is a Stream: set the codec for " + SchemaTypes.describe(c.instances.get(d).body);
      }
      ids.put(def.id, why);
    }
    Map<String, List<HausException>> imported = new LinkedHashMap<>();
    for (int u = 1; u < units.size(); u++) {
      List<HausException> found = warnings.of(u, units.get(u).text);
      if (!found.isEmpty()) {
        imported.put(units.get(u).id, found);
      }
    }
    CompileReport report = new CompileReport(cost, c.graph, c.certificates);
    return new Loaded(defs, templates, own, warnings.of(0, root.text), imported, warnings.leftOut(), pkgs, ids, report);
  }

  /**
   * A schema, loaded: its definitions, the entry file's {@code own} first and then those it imports,
   * and the instance of each; what to point out in the entry file, and by id in those it imports; and
   * the ids of the types of every file, each with why it can have no codec, "" if it can.
   */
  record Loaded(List<SchemaDefinition> definitions, List<Instance> templates, int own, List<HausException> warnings,
      Map<String, List<HausException>> importedWarnings, int warningsLeftOut, List<HausPackage> packages,
      Map<String, String> ids, CompileReport report) {
    Loaded {
      definitions = List.copyOf(definitions);
      templates = List.copyOf(templates);
      importedWarnings = Collections.unmodifiableMap(importedWarnings);
      packages = List.copyOf(packages);
      ids = Map.copyOf(ids);
    }
  }

  private static void add(List<SchemaDefinition> defs, List<Instance> templates, Compiled c, DefRef at) {
    int d = at.unit.first + at.place;
    Def def = c.graph.defs.get(d);
    defs.add(new SchemaDefinition(def.type.name, def.id, List.copyOf(def.type.params), def.type.doc, def.deprecated != null,
        def.deprecated == null ? "" : def.deprecated));
    templates.add(c.instances.get(d));
  }

  /**
   * The id of a file outside packages (spec §13.3, packages.identity.file-prefix), the same in
   * every binding: {@code ./} and its path from the build's root without {@code .schema.haus} at
   * its end ({@code ./billing/order}; an entry file {@code app.haus} keeps its whole name). Files
   * of plain data are named by their paths from the root already.
   */
  private String appId(String path) {
    return SchemaFiles.fileId(opts.virtual != null || opts.root == null ? SchemaFiles.relativeID("", path)
        : SchemaFiles.relativeID(opts.root, path));
  }

  /**
   * The id of a schema compiled from text with no file name (spec §13.3,
   * packages.identity.text-schema): its types are {@code ./schema#Order}.
   */
  static final String TEXT_SCHEMA_ID = "./schema";

  /** The field named {@code _tag} or {@code _args} of a record case, which has no JSON form; null if none. */
  static String reservedField(CaseType c) {
    RecordType r = caseRecord(c);
    if (r == null) {
      return null;
    }
    return r.field("_tag") != null ? "_tag" : r.field("_args") != null ? "_args" : null;
  }

  /** The record of a record case (written inline or by name); null for other cases. */
  static RecordType caseRecord(CaseType c) {
    if (c.payload == Payload.RECORD) {
      return c.rec;
    }
    if (c.payload == Payload.NAMED) {
      Typ t = c.named.resolve();
      return t.kind == Kind.RECORD ? t.rec : null;
    }
    return null;
  }
}
