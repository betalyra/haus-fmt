package org.hausfmt;

import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import org.hausfmt.SchemaTypes.CaseType;
import org.hausfmt.SchemaTypes.FieldType;
import org.hausfmt.SchemaTypes.Kind;
import org.hausfmt.SchemaTypes.Payload;
import org.hausfmt.SchemaTypes.Typ;

/**
 * A value decoded with a schema type (spec §15): what an encoder writes back, in which every value
 * of a {@code Secret} type stays hidden. A secret is no haus value, so the writers, the canonical
 * form and the hash take the {@link #value} only when it holds none, or what the program {@link
 * #reveal reveals}:
 *
 * <pre>{@code
 * Decoded config = type.decode(Haus.parse(text));
 * System.out.println(config);                    // { user: "ada", key: <redacted> }
 * Value full = config.reveal();                  // where the secrets may be seen
 * }</pre>
 *
 * <p>To write it back, encode its revealed value with {@link DecodeOptions#withRevealSecrets}. Only
 * {@code toString} hides the secrets: a JSON library that serializes an object's fields by
 * reflection would write them, so don't hand it one. Immutable.
 */
public final class Decoded {
  private static final String REDACTED = "<redacted>";

  private final Value value;
  private final Typ type;

  /** {@code value}, as {@code type} decoded it. */
  Decoded(Value value, Typ type) {
    this.value = value;
    this.type = type;
  }

  /**
   * The value, which holds no secret.
   *
   * @throws IllegalStateException if it holds one: {@link #reveal} gives it out
   */
  public Value value() {
    if (holdsSecrets()) {
      throw new IllegalStateException("the value holds a Secret, which is no haus value: reveal() gives it out");
    }
    return value;
  }

  /** The value with every secret in it, in full. Call it only where the secrets may be seen. */
  public Value reveal() {
    return value;
  }

  /** Whether a secret is inside. */
  public boolean holdsSecrets() {
    return holdsSecrets(value, type);
  }

  private static boolean holdsSecrets(Value v, Typ t) {
    if (t == null || !t.holdsSecret()) {
      return false;
    }
    if (t.resolve().kind == Kind.SECRET) {
      return true;
    }
    Value[] parts = parts(v);
    for (int i = 0; i < parts.length; i++) {
      if (holdsSecrets(parts[i], partType(v, t, i))) {
        return true;
      }
    }
    return false;
  }

  /**
   * The places of the secrets inside (spec §15), such as {@code $.key} and {@code $.vault["a"]}, in
   * order. They name the secrets, and show nothing of them.
   */
  public List<String> secrets() {
    List<String> out = new ArrayList<>();
    secrets(value, type, new Path(), out);
    return List.copyOf(out);
  }

  private static void secrets(Value v, Typ t, Path path, List<String> out) {
    if (t == null || !t.holdsSecret()) {
      return;
    }
    if (t.resolve().kind == Kind.SECRET) {
      out.add(path.toString());
      return;
    }
    Value[] parts = parts(v);
    // The fields of Tag { … } are at the variant's place.
    boolean payload = v instanceof Value.Variant x && x.payload() != null;
    for (int i = 0; i < parts.length; i++) {
      if (v instanceof Value.Record r) {
        path.key(r.keyAt(i));
      } else if (!payload) {
        path.index(i);
      }
      secrets(parts[i], partType(v, t, i), path, out);
      if (!payload) {
        path.pop();
      }
    }
  }

  /** The items of an array, the values of a record, the arguments of a variant. */
  private static Value[] parts(Value v) {
    return v instanceof Value.Array a ? a.unsafeItems()
        : v instanceof Value.Record r ? r.unsafeValues()
        : v instanceof Value.Variant x ? x.unsafeArgs() : new Value[0];
  }

  /** The type of part {@code i} of {@code v}, which {@code t} decoded; null for one the type doesn't list. */
  private static Typ partType(Value v, Typ t, int i) {
    Typ rt = t.resolve();
    switch (rt.kind) {
      case ARRAY, MAP, MAYBE:
        return rt.elem;
      case RECORD: {
        FieldType f = rt.rec.field(((Value.Record) v).keyAt(i));
        return f == null ? null : f.typ();
      }
      case VARIANT: {
        CaseType c = rt.vrt.caseOf(((Value.Variant) v).tag());
        return c == null || c.payload == Payload.NONE ? null : c.items[i];
      }
      default:
        return null;
    }
  }

  /** {@code v} with a mark in the place of every secret, to be printed: the mark is no number, and nothing else sees it. */
  private static Value redacted(Value v, Typ t) {
    if (t == null || !t.holdsSecret()) {
      return v;
    }
    if (t.resolve().kind == Kind.SECRET) {
      return new Value.Number(REDACTED);
    }
    Value[] parts = parts(v).clone();
    for (int i = 0; i < parts.length; i++) {
      parts[i] = redacted(parts[i], partType(v, t, i));
    }
    return v instanceof Value.Array ? new Value.Array(parts)
        : v instanceof Value.Record r ? new Value.Record(r.unsafeKeys(), parts, r.index(), r.bareKeys())
        : v instanceof Value.Variant x ? new Value.Variant(x.tag(), parts) : v;
  }

  /** The value in the compact layout, on one line, with {@code <redacted>} in the place of each secret. */
  @Override
  public String toString() {
    return LineWriter.toText(redacted(value, type));
  }

  /** Whether {@code o} is an equal value (spec §2) that hides secrets as this one does, or as this one hides none. */
  @Override
  public boolean equals(Object o) {
    return o instanceof Decoded d && value.equals(d.value) && holdsSecrets() == d.holdsSecrets();
  }

  /**
   * That of the value; the same for all that hold secrets, as a hash of the value would let anyone
   * who sees it confirm a guess.
   */
  @Override
  public int hashCode() {
    return holdsSecrets() ? REDACTED.hashCode() : Objects.hashCode(value);
  }
}
