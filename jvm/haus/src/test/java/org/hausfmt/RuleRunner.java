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
import java.util.HashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.hausfmt.SchemaSyntax.Fail;
import org.hausfmt.SchemaSyntax.TypeDef;
import org.hausfmt.SchemaTypes.Instance;

/**
 * The rules runner of the JVM binding (test-suite/rules/formats.md, Appendix A): {@code RuleRunner DIR N} reads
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
      // The errors of comments, whitespace and strings are schema-syntax in a runner; those of what nests too deep
      // and of a number that is too long keep their codes (rules.md §8.1).
      boolean kept = Set.of(ErrorCode.RULE_TOO_LARGE, ErrorCode.NUMBER_TOO_LONG, ErrorCode.TYPE_TOO_DEEP).contains(e.code);
      throw kept ? e : new Fail(e.pos, ErrorCode.SCHEMA_SYNTAX, e.msg);
    }
    undefined(f);
    while (true) {
      try {
        return new Loaded(text, SchemaLoader.alone(text, f));
      } catch (Fail e) {
        if (RULES.contains(e.code)) {
          throw e;
        }
        // Another error of core §14 (type R = R): left out, and Any to those that name it.
        any(f.types.stream().filter(d -> d.pos <= e.pos).reduce((a, b) -> b).orElseThrow());
      }
    }
  }

  /** The errors a runner reports once a file is read; the others of core §14 it leaves out. */
  private static final Set<ErrorCode> RULES = Set.of(ErrorCode.RULE_INVALID, ErrorCode.RULE_TOO_LARGE, ErrorCode.SCHEMA_TOO_LARGE);

  private static void any(TypeDef d) {
    d.ty = new SchemaSyntax.Ty(SchemaSyntax.TyKind.NAME, d.ty.pos);
    d.ty.name = "Any";
  }

  /**
   * Makes the types that name one the file doesn't define {@code Any}, and the rules of those that
   * reach one empty, and so {@code rule-invalid} in their first step; that of a type defined twice too.
   */
  private static void undefined(SchemaSyntax.File f) {
    Map<String, TypeDef> first = new HashMap<>();
    f.types.forEach(d -> first.putIfAbsent(d.name, d));
    Map<TypeDef, List<TypeDef>> namedBy = new HashMap<>();
    Set<TypeDef> reach = new LinkedHashSet<>();
    for (TypeDef d : f.types) {
      Set<String> names = new LinkedHashSet<>();
      SchemaSyntax.walkTy(d.ty, t -> {
        if (t.kind == SchemaSyntax.TyKind.NAME || t.kind == SchemaSyntax.TyKind.PARAM && !d.params.contains(t.name)) {
          names.add(t.name);
        }
        t.spreads.forEach(s -> names.add(s.name()));
      });
      names.removeAll(SchemaSyntax.PRELUDE.keySet());
      if (!first.keySet().containsAll(names)) {
        any(d);
        reach.add(d);
      } else {
        names.forEach(n -> namedBy.computeIfAbsent(first.get(n), k -> new ArrayList<>()).add(d));
      }
    }
    List<TypeDef> work = new ArrayList<>(reach);
    for (int i = 0; i < work.size(); i++) {
      for (TypeDef d : namedBy.getOrDefault(work.get(i), List.of())) {
        if (reach.add(d)) {
          work.add(d);
        }
      }
    }
    for (TypeDef d : f.types) {
      if (first.get(d.name) != d || d.rule != null && reach.contains(d)) {
        d.rule = new RuleAst.Rule(d.pos, "", List.of(), List.of());
      }
    }
  }

  private static final String NOT_A_TYPE = "not a type of these rules";

  /** A rules file that loads, and the answers to its case lines. */
  static final class Loaded {
    final String text;
    final Map<String, Instance> types = new HashMap<>();
    /** The schema of the whole file, for {@code =} lines, or the core's error; made when first needed. */
    private Schema schema;
    private HausException schemaError;

    Loaded(String text, SchemaLoader.Loaded rules) {
      this.text = text;
      rules.templates().forEach(i -> types.put(i.name, i));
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
      Instance type = types.get(name);
      if (type == null) {
        return "no " + hex(NOT_A_TYPE);
      }
      TypeRule rule = type.typeRule;
      if (rule == null) {
        return "ok";
      }
      String why;
      try {
        why = tag ? rule.checkTag(s, new long[1]) : rule.check(new Value.Variant(name, new Value[] {new Value.Text(s)}));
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
