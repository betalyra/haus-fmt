package org.hausfmt;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * Resolved types: what a schema means once its names are looked up, its imports loaded and its
 * generic types applied (spec §14, §15). Named types are instances, shared by every use; a
 * reference to one is a {@link Typ} of kind {@code REF}, which decoding follows to where its names
 * lead in one step.
 */
final class SchemaTypes {
  private SchemaTypes() {}

  enum Kind {
    STRING("String"),
    BYTES("Bytes"),
    BOOL("Bool"),
    DECIMAL("Decimal"),
    INT("Int"),
    INT8("Int8"),
    INT16("Int16"),
    INT32("Int32"),
    INT64("Int64"),
    UINT8("UInt8"),
    UINT16("UInt16"),
    UINT32("UInt32"),
    UINT64("UInt64"),
    FLOAT32("Float32"),
    FLOAT64("Float64"),
    ANY("Any"),
    TIME(null), // a std/time type: name
    ARRAY(null), // elem
    MAP(null), // elem
    MAYBE(null), // elem
    SECRET(null), // elem
    RECORD(null), // rec
    VARIANT(null), // vrt (Result too, as closed < Err e | Ok a >)
    REF(null), // inst: a named type
    PARAM(null); // name: a type parameter, only in the template of a generic type

    /** The prelude's name of a builtin type without parameters; null for the others. */
    final String builtin;

    Kind(String builtin) {
      this.builtin = builtin;
    }

    boolean isInteger() {
      return compareTo(INT) >= 0 && compareTo(UINT64) <= 0;
    }
  }

  /** The prelude's types without parameters, by name. */
  static final Map<String, Kind> BUILTINS = new HashMap<>();

  /** Every type of the prelude, by name; {@code Stream} is only the whole type of a definition. */
  static final Map<String, Kind> PRELUDE = new HashMap<>(Map.of("Array", Kind.ARRAY, "Map", Kind.MAP,
      "Maybe", Kind.MAYBE, "Secret", Kind.SECRET, "Result", Kind.VARIANT));

  static {
    for (Kind k : Kind.values()) {
      if (k.builtin != null) {
        BUILTINS.put(k.builtin, k);
      }
    }
    PRELUDE.putAll(BUILTINS);
  }

  /**
   * The keys and tags that a schema's files write, each once, by number: every record and variant
   * with it, copied ones too, refers to its number, so no text is hashed or compared again.
   */
  static final class Names {
    private final Map<String, Integer> numbers = new HashMap<>();
    private final List<String> texts = new ArrayList<>();

    /** The number of {@code text}, a new one if it has none. */
    int add(String text) {
      Integer known = numbers.putIfAbsent(text, texts.size());
      if (known != null) {
        return known;
      }
      texts.add(text);
      return texts.size() - 1;
    }

    /** The number of {@code text}, or -1. */
    int find(String text) {
      Integer n = numbers.get(text);
      return n == null ? -1 : n;
    }

    /** The text that {@link #add} was first given for {@code number}. */
    String text(int number) {
      return texts.get(number);
    }

    int size() {
      return texts.size();
    }
  }

  /** An odd number to hash with, another one in each process. */
  static final int SEED = new java.security.SecureRandom().nextInt() | 1;

  /**
   * The places of a record's fields or a variant's cases by the numbers of their names: a table with
   * open addressing. Its hash is another one in each process, so no schema can choose collisions.
   */
  private static final class Index {
    /** The number of fields or cases from which lookups use an index. */
    static final int FROM = 9;

    private final Names names;
    private final int shift;
    /** A number and its place, plus 1; 0 where the table is free. */
    private final long[] table;

    Index(Names names, int count) {
      this.names = names;
      int bits = 33 - Integer.numberOfLeadingZeros(count);
      this.shift = 32 - bits;
      this.table = new long[1 << bits];
    }

    void put(int name, int place) {
      int i = name * SEED >>> shift;
      while (table[i] != 0) {
        i = i + 1 & table.length - 1;
      }
      table[i] = (long) name << 32 | place + 1;
    }

    int get(String text) {
      int name = names.find(text);
      if (name < 0) {
        return -1;
      }
      for (int i = name * SEED >>> shift; table[i] != 0; i = i + 1 & table.length - 1) {
        if (table[i] >>> 32 == name) {
          return (int) table[i] - 1;
        }
      }
      return -1;
    }
  }

  /** A resolved type. */
  static final class Typ {
    final Kind kind;
    String name; // TIME, PARAM
    Typ elem; // ARRAY, MAP, MAYBE, SECRET
    RecordType rec;
    VariantType vrt;
    Instance inst; // REF
    /** For a MAYBE: whether its schema-based JSON writes None as null (spec §16.3). */
    boolean jsonNull;
    /** For a type that is no reference: whether it is a Secret or one stands in it, at any depth. */
    boolean secretInside;

    Typ(Kind kind) {
      this.kind = kind;
    }

    /**
     * Whether a {@code Secret} stands in the type, through names too (spec §15): a value it doesn't
     * accept may be that secret, so an error about it names only its kind.
     */
    boolean holdsSecret() {
      return resolve().secretInside;
    }

    static Typ of(Kind kind, Typ elem) {
      Typ t = new Typ(kind);
      t.elem = elem;
      return t;
    }

    static Typ named(Kind kind, String name) {
      Typ t = new Typ(kind);
      t.name = name;
      return t;
    }

    /** The type a reference stands for; other types themselves. */
    Typ resolve() {
      return kind == Kind.REF ? inst.head.body : this;
    }
  }

  /** Whether {@code t} is {@code std/uuid}'s {@code Uuid}, directly or through aliases. */
  static boolean isStdUuid(Typ t) {
    return t.kind == Kind.REF && "std/uuid#Uuid".equals(t.inst.head.id);
  }

  /** {@code { … }} or {@code closed { … }}. */
  static final class RecordType {
    final boolean closed;
    final FieldType[] fields;
    /** The fields that aren't optional, in order. */
    final FieldType[] required;
    /** For records with many fields; null for small ones. */
    private final Index index;

    RecordType(boolean closed, FieldType[] fields, Names names) {
      this.closed = closed;
      this.fields = fields;
      this.required = Arrays.stream(fields).filter(f -> !f.optional()).toArray(FieldType[]::new);
      this.index = fields.length >= Index.FROM ? new Index(names, fields.length) : null;
      for (int i = 0; index != null && i < fields.length; i++) {
        index.put(fields[i].name, i);
      }
    }

    /** {@link #indexOf(String)}, for a key that mostly is that of the field at {@code guess}, if there is one. */
    int indexOf(String key, int guess) {
      return guess < fields.length && fields[guess].key.equals(key) ? guess : indexOf(key);
    }

    /** The place of the field {@code key}, or -1. */
    int indexOf(String key) {
      if (index != null) {
        return index.get(key);
      }
      for (int i = 0; i < fields.length; i++) {
        if (fields[i].key.equals(key)) {
          return i;
        }
      }
      return -1;
    }

    /** The field {@code key}, or null. */
    FieldType field(String key) {
      int i = indexOf(key);
      return i < 0 ? null : fields[i];
    }
  }

  /**
   * A field of a record: its key, and the key's number among the schema's {@link Names}; {@code
   * deprecated} is the {@code @deprecated} message, null if not deprecated. Spreads share it.
   */
  record FieldType(String key, int name, boolean optional, Typ typ, String deprecated) {}

  /** What a tag takes (spec §15, "Variants"). */
  enum Payload {
    NONE, // Tag
    RECORD, // Tag { … }: one record
    NAMED, // Tag R, R a named type that is a record: a record case too
    POSITIONAL // Tag A B: exactly these values
  }

  /** A case of a variant; {@code name} is the number of its tag among the schema's {@link Names}. Spreads share it. */
  static final class CaseType {
    final String tag;
    final int name;
    final Payload payload;
    final RecordType rec; // RECORD
    final Typ named; // NAMED
    /** The types of its arguments, that of the record of a record case included; null for NONE. */
    final Typ[] items;
    final String deprecated;

    CaseType(String tag, int name, Payload payload, RecordType rec, Typ named, Typ[] items, String deprecated) {
      this.tag = tag;
      this.name = name;
      this.payload = payload;
      this.rec = rec;
      this.named = named;
      this.items = items;
      this.deprecated = deprecated;
    }
  }

  /** {@code < … >} or {@code closed < … >}. */
  static final class VariantType {
    final boolean open;
    final CaseType[] cases;
    private final Index index;
    /** A closed variant whose tags have no payload: its schema-based JSON is the tag as a string. */
    final boolean enumLike;

    VariantType(boolean open, CaseType[] cases, Names names) {
      this.open = open;
      this.cases = cases;
      this.enumLike = !open && Arrays.stream(cases).allMatch(c -> c.payload == Payload.NONE);
      this.index = cases.length >= Index.FROM ? new Index(names, cases.length) : null;
      for (int i = 0; index != null && i < cases.length; i++) {
        index.put(cases[i].name, i);
      }
    }

    /** The place of the case of {@code tag}, or -1: dispatch is one lookup (§9.8). */
    int indexOf(String tag) {
      if (index != null) {
        return index.get(tag);
      }
      for (int i = 0; i < cases.length; i++) {
        if (cases[i].tag.equals(tag)) {
          return i;
        }
      }
      return -1;
    }

    CaseType caseOf(String tag) {
      int i = indexOf(tag);
      return i < 0 ? null : cases[i];
    }
  }

  /**
   * A named type applied to arguments: its body, with the arguments in place of the parameters. A
   * generic definition by itself is a template, whose arguments are its parameters.
   */
  static final class Instance {
    final String name;
    final String id; // the type's id (spec §13.3): @haus-fmt/money@1#Money
    final int def; // its definition's number
    final Typ[] args;
    /** The type that refers to it: one for all uses. */
    final Typ ref = new Typ(Kind.REF);
    Typ body = ref;
    /** Where its names lead: the instance whose body is no name. */
    Instance head;
    /** Set for {@code type Events = Stream Event}: a file of bodies. */
    boolean stream;
    /**
     * The type's rule in the rule language (spec/rules.md §9), or null for a type without one. Set
     * once, when the schema is compiled.
     */
    TypeRule typeRule;

    Instance(String name, String id, int def, Typ[] args) {
      this.name = name;
      this.id = id;
      this.def = def;
      this.args = args;
      ref.inst = this;
    }
  }

  // How much of a type a description shows.
  private static final int SHOWN_LEVELS = 6;
  private static final int SHOWN_NAMES = 2;
  private static final int SHOWN_ARGS = 4;
  private static final int SHOWN_TAGS = 6;

  /**
   * A short description of a type, as in a schema: {@code Array Line}, {@code Maybe Int}, {@code
   * one of A, B} (for messages). Its length is bounded (spec §9, item 2): names are cut, and what is
   * nested deep, in the arguments of names above all, is left out.
   */
  static String describe(Typ t) {
    return describe(t, 0, 0);
  }

  private static String describe(Typ t, int levels, int names) {
    return switch (t.kind) {
      case TIME -> t.name;
      case PARAM -> SchemaText.quote(t.name);
      case ARRAY -> "Array " + part(t.elem, levels, names);
      case MAP -> "Map " + part(t.elem, levels, names);
      case MAYBE -> "Maybe " + part(t.elem, levels, names);
      case SECRET -> "Secret " + part(t.elem, levels, names);
      case RECORD -> "a record";
      case VARIANT -> tags(t.vrt);
      case REF -> {
        StringBuilder b = new StringBuilder(SchemaText.quote(t.inst.name));
        for (int i = 0; i < Math.min(t.inst.args.length, SHOWN_ARGS); i++) {
          b.append(' ').append(part(t.inst.args[i], levels, names + 1));
        }
        yield b.append(t.inst.args.length > SHOWN_ARGS ? " …" : "").toString();
      }
      default -> t.kind.builtin;
    };
  }

  /** The types of a case's arguments, separated by commas, as {@link #describe(Typ)} shows them. */
  static String describe(Typ[] args) {
    StringBuilder b = new StringBuilder();
    for (int i = 0; i < Math.min(args.length, SHOWN_ARGS); i++) {
      b.append(i > 0 ? ", " : "").append(describe(args[i]));
    }
    return b.append(args.length > SHOWN_ARGS ? ", …" : "").toString();
  }

  /** A type inside another one, in parentheses where the schema would have them. */
  private static String part(Typ t, int levels, int names) {
    if (levels == SHOWN_LEVELS || names > SHOWN_NAMES) {
      return "…";
    }
    String d = describe(t, levels + 1, names);
    return d.contains(" ") ? "(" + d + ")" : d;
  }

  /** The tags of a variant, for messages: {@code one of A, B}, or {@code any tag} for {@code < >}. */
  static String tags(VariantType v) {
    if (v.cases.length == 0) {
      return "any tag";
    }
    StringBuilder b = new StringBuilder("one of ");
    for (int i = 0; i < Math.min(v.cases.length, SHOWN_TAGS); i++) {
      b.append(i > 0 ? ", " : "").append(SchemaText.quote(v.cases[i].tag));
    }
    return b.append(v.cases.length > SHOWN_TAGS ? ", …" : "").toString();
  }
}
