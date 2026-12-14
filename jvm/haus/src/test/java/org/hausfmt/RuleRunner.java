package org.hausfmt;

import java.io.IOException;
import java.io.PrintStream;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.hausfmt.SchemaSyntax.Fail;
import org.hausfmt.SchemaSyntax.TypeDef;
import org.hausfmt.SchemaTypes.Instance;
import org.hausfmt.SchemaTypes.Typ;

/**
 * The rules runner of the JVM binding (spec/rules.md Appendix A): {@code RuleRunner DIR N} reads
 * {@code DIR/00000.rules} and {@code DIR/00000.cases} to {@code N - 1} and prints, for each, how
 * the rules load and the answer to each case line. Run by {@code jvm/scripts/rule-runner.sh} and by
 * {@link RulesSuiteTest}; not part of the published library.
 */
public final class RuleRunner {
  private RuleRunner() {}

  public static void main(String[] args) throws IOException {
    if (args.length != 2) {
      System.err.println("usage: RuleRunner DIR N");
      System.exit(2);
    }
    Path dir = Path.of(args[0]);
    int n = Integer.parseInt(args[1]);
    PrintStream out = new PrintStream(new java.io.FileOutputStream(java.io.FileDescriptor.out), false,
        StandardCharsets.UTF_8);
    for (int k = 0; k < n; k++) {
      String id = String.format("%05d", k);
      byte[] rules;
      byte[] cases;
      try {
        rules = Files.readAllBytes(dir.resolve(id + ".rules"));
        Path c = dir.resolve(id + ".cases");
        cases = Files.exists(c) ? Files.readAllBytes(c) : new byte[0];
      } catch (IOException e) {
        out.flush();
        System.err.println("can't read " + dir.resolve(id) + ": " + e.getMessage());
        System.exit(1);
        return;
      }
      out.print(run(id, rules, cases));
      out.flush();
    }
    out.flush();
  }

  /** The output for one rules file and its cases. */
  static String run(String k, byte[] rules, byte[] cases) {
    StringBuilder out = new StringBuilder();
    String text = utf8(rules);
    if (text == null) {
      return out.append(k).append(" load err invalid-utf8\n").toString();
    }
    Loaded loaded;
    try {
      loaded = load(text);
    } catch (Fail f) {
      return out.append(k).append(" load err ").append(f.code.code()).append('\n').toString();
    }
    out.append(k).append(" load ok\n");
    String all = new String(cases, StandardCharsets.UTF_8);
    int i = 0;
    for (String line : all.split("\n", -1)) {
      if (line.endsWith("\r")) {
        line = line.substring(0, line.length() - 1);
      }
      if (line.isBlank()) {
        continue;
      }
      out.append(k).append(' ').append(i++).append(' ').append(loaded.answer(line)).append('\n');
    }
    return out.toString();
  }

  /** The rules of a file, loaded as a runner loads them: the rule language's checks, none of core §14. */
  static Loaded load(String text) {
    SchemaSyntax.File f;
    try {
      f = SchemaSyntax.parseRules(text);
    } catch (Fail e) {
      // Every syntax error is schema-syntax in a runner, those of comments and strings too; a number of the rule
      // language over 1000 characters keeps number-too-long (rules.md §3.2).
      boolean kept = e.code == ErrorCode.RULE_TOO_LARGE || e.code == ErrorCode.NUMBER_TOO_LONG;
      throw kept ? e : new Fail(e.pos, ErrorCode.SCHEMA_SYNTAX, e.msg);
    }
    Map<TypeDef, TypeRule> rules = RuleCheck.check(f, new Closures(text, f));
    return new Loaded(text, f, rules);
  }

  /** The types a runner resolves: for each type, the types its shape reaches, resolved without imports. */
  private static final class Closures implements RuleCheck.Shapes {
    final String text;
    final Map<String, TypeDef> first = new LinkedHashMap<>();
    final List<TypeDef> order;
    final Map<TypeDef, Instance> resolved = new IdentityHashMap<>();
    final Set<TypeDef> unresolved = new HashSet<>();
    /** Each type's place in the file. */
    final Map<TypeDef, Integer> index = new IdentityHashMap<>();

    Closures(String text, SchemaSyntax.File f) {
      this.text = text;
      this.order = f.types;
      for (TypeDef d : f.types) {
        first.putIfAbsent(d.name, d);
        index.put(d, index.size());
      }
    }

    Instance instance(TypeDef def) {
      if (unresolved.contains(def)) {
        return null;
      }
      Instance known = resolved.get(def);
      if (known != null) {
        return known;
      }
      Instance inst = resolve(def);
      if (inst == null) {
        unresolved.add(def);
      } else {
        resolved.put(def, inst);
      }
      return inst;
    }

    private Instance resolve(TypeDef def) {
      Set<TypeDef> closure = new HashSet<>();
      List<TypeDef> work = new ArrayList<>();
      closure.add(def);
      work.add(def);
      while (!work.isEmpty()) {
        TypeDef d = work.remove(work.size() - 1);
        List<String> names = new ArrayList<>();
        SchemaSyntax.walkTy(d.ty, t -> {
          if (t.kind == SchemaSyntax.TyKind.NAME) {
            names.add(t.name);
          }
          for (SchemaSyntax.SpreadDef s : t.spreads) {
            names.add(s.name());
          }
        });
        for (String name : names) {
          if (SchemaSyntax.PRELUDE.containsKey(name)) {
            continue;
          }
          TypeDef next = first.get(name);
          if (next == null) {
            return null;
          }
          if (closure.add(next)) {
            work.add(next);
          }
        }
      }
      // The closure's types in source order: sorted by their place, not found by a scan of every type (which made
      // a file of n types load in n² steps).
      List<TypeDef> reached = new ArrayList<>();
      for (TypeDef d : closure) {
        if (first.get(d.name) == d) {
          reached.add(d);
        }
      }
      reached.sort(Comparator.comparingInt(index::get));
      SchemaSyntax.File g = new SchemaSyntax.File();
      g.types.addAll(reached);
      try {
        return SchemaLoader.resolveLenient(text, g).get(def.name);
      } catch (Fail | HausException e) {
        return null;
      }
    }

    @Override
    public Typ body(TypeDef def) {
      Instance inst = instance(def);
      return inst == null ? null : inst.body;
    }

    @Override
    public String example(TypeDef def, Value v) {
      Typ ref = new Typ(SchemaTypes.Kind.REF);
      ref.inst = instance(def);
      return Decoder.shapeError(ref, v);
    }

    @Override
    public boolean runner() {
      return true;
    }
  }

  private static final String NOT_A_TYPE = "not a type of these rules";

  /** A rules file that loads, and the answers to its case lines. */
  static final class Loaded {
    final String text;
    final Map<String, TypeDef> types = new HashMap<>();
    final Map<TypeDef, TypeRule> rules;
    /** The schema of the whole file, for {@code =} lines, or the core's error; made when first needed. */
    private Schema schema;
    private HausException schemaError;

    Loaded(String text, SchemaSyntax.File f, Map<TypeDef, TypeRule> rules) {
      this.text = text;
      this.rules = rules;
      for (TypeDef d : f.types) {
        types.putIfAbsent(d.name, d);
      }
    }

    String answer(String line) {
      String[] fields = line.split(" ", -1);
      String head = fields[0];
      String hex = fields.length > 1 ? fields[1] : "";
      byte[] bytes = unhex(hex);
      if (bytes == null) {
        return "err bad-hex";
      }
      String s = utf8(bytes);
      if (s == null) {
        return "err invalid-utf8";
      }
      if (head.startsWith("=")) {
        return whole(head.substring(1), s);
      }
      boolean tag = head.startsWith("@");
      String name = tag ? head.substring(1) : head;
      TypeDef d = types.get(name);
      if (d == null) {
        return "no " + hex(NOT_A_TYPE);
      }
      TypeRule rule = rules.get(d);
      if (rule == null) {
        return "ok";
      }
      String why;
      try {
        why = tag ? rule.checkTagText(s) : rule.checkCaseText(name, s);
      } catch (RuntimeException e) {
        // A case that doesn't take one String: outside the format (Appendix A), answered somehow.
        return "ok";
      }
      return why == null ? "ok" : "no " + hex(why);
    }

    /** An {@code =} line: the value decoded with the type, as a schema binding decodes it. */
    private String whole(String name, String s) {
      if (!types.containsKey(name)) {
        return "no " + hex(NOT_A_TYPE);
      }
      if (schema == null && schemaError == null) {
        try {
          schema = Schema.parse(text);
        } catch (HausException e) {
          schemaError = e;
        }
      }
      if (schemaError != null) {
        return "err " + schemaError.code().code();
      }
      SchemaType type = schema.type(name);
      try {
        type.decode(Haus.parse(s));
        return "ok";
      } catch (HausException e) {
        if (e.code() != ErrorCode.RULE_REJECTED) {
          return "err " + e.code().code();
        }
        if ("$".equals(e.path()) && type.id().equals(e.type())) {
          return "no " + hex(e.reason());
        }
        return "at " + e.path() + " " + hex(e.reason());
      }
    }
  }

  /** The text of UTF-8 bytes, or null if they aren't UTF-8. */
  static String utf8(byte[] b) {
    try {
      return StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
          .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(b)).toString();
    } catch (CharacterCodingException e) {
      return null;
    }
  }

  /** The bytes of lowercase hex, or null for an odd number of digits or another character. */
  static byte[] unhex(String hex) {
    if (hex.length() % 2 != 0) {
      return null;
    }
    byte[] out = new byte[hex.length() / 2];
    for (int i = 0; i < hex.length(); i += 2) {
      int a = digit(hex.charAt(i));
      int b = digit(hex.charAt(i + 1));
      if (a < 0 || b < 0) {
        return null;
      }
      out[i / 2] = (byte) (a << 4 | b);
    }
    return out;
  }

  private static int digit(char c) {
    return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
  }

  static String hex(String s) {
    StringBuilder b = new StringBuilder();
    for (byte x : s.getBytes(StandardCharsets.UTF_8)) {
      b.append(Character.forDigit(x >> 4 & 0xf, 16)).append(Character.forDigit(x & 0xf, 16));
    }
    return b.toString();
  }
}
