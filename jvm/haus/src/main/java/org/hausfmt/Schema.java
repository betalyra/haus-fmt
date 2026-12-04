package org.hausfmt;

import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.TreeSet;
import org.hausfmt.SchemaTypes.Instance;

/**
 * A compiled schema (spec §14, spec/packages.md): its files' imports resolved, every rule of §14
 * and of the package layer checked, so that its types decode in time linear in the input, and the
 * rules of its types (spec/rules.md), in every file it loads, compiled. Immutable and safe for
 * concurrent use.
 *
 * <pre>{@code
 * Schema schema = Schema.compile(Sources.read(Path.of("order.schema.haus")).withPackage(acme))
 *     .withCodec(InstantAsJavaTime.CODEC);
 * Order order = schema.codec("Order", Order.class).decode(text);
 * }</pre>
 *
 * <p>Packages go with the sources, before the compile ({@link Sources#withPackage}); codecs go on
 * the compiled schema ({@link #withCodec}), and every type, typed codec and decode of it uses them.
 *
 * <p>Errors are {@link HausException}s with a code (spec §17) and, for a mistake in a schema file,
 * its line and column; a mistake in an imported file is reported at the import, with its place in
 * that file.
 */
public final class Schema {
  private final List<SchemaDefinition> definitions;
  private final List<Instance> templates;
  private final int own;
  private final List<HausException> warnings;
  private final List<HausPackage> packages;
  private final Map<String, Integer> byName = new HashMap<>();
  /**
   * The ids of the types of every file compiled (its own, and those of the files and packages it
   * imports), each with why it can have no codec ("" if it can).
   */
  private final Map<String, String> ids;

  private final Codecs codecs;

  Schema(List<SchemaDefinition> definitions, List<Instance> templates, int own, List<HausException> warnings,
      List<HausPackage> packages, Map<String, String> ids) {
    this(definitions, templates, own, warnings, packages, Map.copyOf(ids), Codecs.NONE);
  }

  private Schema(List<SchemaDefinition> definitions, List<Instance> templates, int own, List<HausException> warnings,
      List<HausPackage> packages, Map<String, String> ids, Codecs codecs) {
    this.definitions = List.copyOf(definitions);
    this.templates = List.copyOf(templates);
    this.own = own;
    this.warnings = List.copyOf(warnings);
    this.packages = List.copyOf(packages);
    this.ids = ids;
    this.codecs = codecs;
    for (int i = 0; i < definitions.size(); i++) {
      byName.put(definitions.get(i).name(), i);
    }
  }

  /**
   * Compiles the sources with the packages they were given and the official ones: imports
   * resolved, every rule of the schema language checked, and the rules of every file loaded, the
   * packages' and the standard modules' included, checked and compiled (spec/rules.md §8). A
   * package it reaches whose manifest has the field {@code rules} of packages.md 0.2 is {@code
   * package-manifest}. It reads no file.
   *
   * @throws HausException for a mistake in the schema or its packages
   */
  public static Schema compile(Sources sources) {
    return SchemaLoader.compile(Objects.requireNonNull(sources, "sources"));
  }

  /** {@link #compile} of the schema text alone ({@link Sources#of(String)}). */
  public static Schema parse(String text) {
    return compile(Sources.of(text));
  }

  /** {@link #compile} of the schema text alone, as UTF-8 bytes ({@link Sources#of(byte[])}). */
  public static Schema parse(byte[] text) {
    return compile(Sources.of(text));
  }

  /** Reads the schema file at {@code path} ({@link Sources#read(Path)}) and compiles it without packages but the official ones. */
  public static Schema load(Path path) {
    return compile(Sources.read(path));
  }

  /**
   * This schema with codecs (spec §13.4): each chooses the host type of the named type whose id it
   * gives, runs after the type's schema, its rule included, and may reject more values, never
   * fewer. Every type, typed codec and decode of the new schema uses them.
   *
   * <p>A codec whose id no type has never runs: the new schema's {@link #warnings()} have an {@code
   * unused-codec} for it.
   *
   * @throws IllegalArgumentException if two codecs are for one id, also one set before (spec
   *     packages.md §7), or one is for a type that can't have one: a generic type ({@code
   *     prelude#Maybe}) or a {@code Stream} definition
   */
  public Schema withCodec(Codec<?>... more) {
    return withCodecs(Arrays.asList(more));
  }

  /** {@link #withCodec} of a collection. */
  public Schema withCodecs(Collection<? extends Codec<?>> more) {
    List<Codec<?>> all = new ArrayList<>(codecs.all());
    for (Codec<?> c : more) {
      String id = Objects.requireNonNull(c, "codec").typeId();
      String why = ids.get(id);
      if (why != null && !why.isEmpty()) {
        throw new IllegalArgumentException("a codec for " + id + " never runs: " + why);
      }
      if (id.startsWith("prelude#") && SchemaLoader.GENERIC.containsKey(id.substring("prelude#".length()))) {
        throw new IllegalArgumentException("a codec for " + id + " never runs: " + id.substring("prelude#".length())
            + " is generic: a codec is for a named type without parameters");
      }
      all.add(c);
    }
    Codecs set = Codecs.of(all);
    List<HausException> out = new ArrayList<>(warnings);
    out.removeIf(w -> w.code() == ErrorCode.UNUSED_CODEC);
    out.addAll(unusedCodecs(set));
    return new Schema(definitions, templates, own, out, packages, ids, set);
  }

  /**
   * The {@code unused-codec} warnings (spec §13.4, "A codec that matches no type"): one for each
   * codec whose id is no type of the prelude, of a standard module, nor of the schema's files and the
   * packages they import, such as a typo or {@code @haus-fmt/money@2#Money} when the schema imports
   * major 1. Sorted by id, at no place.
   */
  private List<HausException> unusedCodecs(Codecs set) {
    List<HausException> out = new ArrayList<>();
    for (String id : new TreeSet<>(set.ids())) {
      if (!ids.containsKey(id) && !standardId(id)) {
        out.add(HausException.of(ErrorCode.UNUSED_CODEC, "a codec is set for " + id
            + ", but no type has that id: it never runs, and its values are checked by the schema only"));
      }
    }
    return out;
  }

  /** Whether {@code id} is the id of a type of the prelude or of a standard module. */
  private static boolean standardId(String id) {
    if (id.startsWith("prelude#")) {
      return SchemaTypes.BUILTINS.containsKey(id.substring("prelude#".length()));
    }
    int hash = id.indexOf('#');
    if (!id.startsWith("std/") || hash < 0) {
      return false;
    }
    String module = id.substring("std/".length(), hash);
    return StdModules.exists(module) && StdModules.types(module).contains(id.substring(hash + 1));
  }

  /**
   * The definition called {@code name}, which must have no parameters, with the schema's codecs.
   *
   * @throws HausException {@code unknown-type} if there is none, {@code wrong-arity} if it has
   *     parameters
   */
  public SchemaType type(String name) {
    Integer i = byName.get(name);
    if (i == null) {
      throw HausException.of(ErrorCode.UNKNOWN_TYPE, "the schema has no type " + SchemaText.quote(name));
    }
    if (!definitions.get(i).params().isEmpty()) {
      throw HausException.of(ErrorCode.WRONG_ARITY, name + " needs arguments, so it can't describe a whole file");
    }
    return new SchemaType(templates.get(i), name, codecs);
  }

  /** Decodes {@code v} with the type called {@code name}; see {@link SchemaType#decode}. */
  public Value decode(String name, Value v) {
    return type(name).decode(v);
  }

  /**
   * The typed codec of the type called {@code name} as the host class, with the schema's codecs;
   * see {@link HausCodec}.
   *
   * @throws IllegalArgumentException if the class doesn't fit the type
   */
  public <T> HausCodec<T> codec(String name, Class<T> host) {
    return HausCodec.of(type(name), host);
  }

  /** {@link #codec(String, Class)} with options: limits. */
  public <T> HausCodec<T> codec(String name, Class<T> host, DecodeOptions options) {
    return HausCodec.of(type(name), host, options);
  }

  /** The file's own definitions, in source order. */
  public List<SchemaDefinition> definitions() {
    return definitions.subList(0, own);
  }

  /** The types the file imports from packages, files and std/uuid (not std/time, built in), by the name they have in it. */
  public List<SchemaDefinition> imported() {
    return definitions.subList(own, definitions.size());
  }

  /** Every schema package the schema reaches, by name: the values it was given, and the official ones. */
  public List<HausPackage> packages() {
    return packages;
  }

  /**
   * What to point out: in the file (not in the files it imports), in source order, attributes
   * this version doesn't define ({@code unknown-attribute}), uses of deprecated types ({@code
   * deprecated}), and record cases with no schema-based JSON form ({@code no-json-form}); then, at
   * no place and sorted by id, the codecs that match no type ({@code unused-codec}).
   */
  public List<HausException> warnings() {
    return warnings;
  }

  /** The codecs set, by type id. */
  public Map<String, Codec<?>> codecs() {
    Map<String, Codec<?>> out = new LinkedHashMap<>();
    for (Codec<?> c : codecs.all()) {
      out.put(c.typeId(), c);
    }
    return java.util.Collections.unmodifiableMap(out);
  }
}
