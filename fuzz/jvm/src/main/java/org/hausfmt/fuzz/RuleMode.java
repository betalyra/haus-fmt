package org.hausfmt.fuzz;

import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.Function;
import org.hausfmt.Codec;
import org.hausfmt.Haus;
import org.hausfmt.HausCodec;
import org.hausfmt.HausException;
import org.hausfmt.Schema;
import org.hausfmt.SchemaType;
import org.hausfmt.Value;
import org.hausfmt.ext.geo.GeoCodecs;
import org.hausfmt.ext.money.MoneyCodecs;
import org.hausfmt.ext.uuid.UuidCodecs;

/**
 * The rule fuzzer's mode ({@code rules.ts}), as the Go runner's (fuzz/go/rule.go): lines
 * {@code TYPE HEX} (a value's haus text as hex UTF-8). The value is decoded with the type of its
 * official package or standard module, built into the library with the rules in its schema, and
 * its codecs ({@link MoneyCodecs#MONEY} and {@link MoneyCodecs#CURRENCY}, {@link GeoCodecs#LATLNG}
 * and {@link GeoCodecs#BBOX}, {@link UuidCodecs#UUID} of std/uuid, which runs {@code
 * java.util.UUID} both ways), turned into the host value by the type's codec and encoded again:
 * {@code ok <canonical form>}, or {@code err <place> <code> <reason>}. Encoding what was decoded
 * must work, so an encoding error is {@code crash …}.
 */
final class RuleMode {
  private RuleMode() {}

  /** A type of an official package or standard module, with its schema's codecs. */
  private record Checked(SchemaType type, Codec<?> codec) {}

  /** An official package or a standard module, as an import names it, and its codecs, by type name. */
  private record Module(String name, Map<String, Codec<?>> codecs) {}

  private static final List<Module> MODULES = List.of(
      new Module("@haus-fmt/money@1", Map.of("Money", MoneyCodecs.MONEY, "Currency", MoneyCodecs.CURRENCY)),
      new Module("@haus-fmt/geo@1", Map.of("LatLng", GeoCodecs.LATLNG, "BBox", GeoCodecs.BBOX)),
      new Module("std/uuid", Map.of("Uuid", UuidCodecs.UUID)));

  /** Each module's types with its codecs, by type name. */
  private static Map<String, Checked> types() {
    Map<String, Checked> out = new HashMap<>();
    for (Module p : MODULES) {
      Schema s = Schema.parse("import " + p.name + " (" + String.join(", ", p.codecs.keySet()) + ")")
          .withCodecs(p.codecs.values());
      p.codecs.forEach((name, codec) -> out.put(name, new Checked(s.type(name), codec)));
    }
    return out;
  }

  static Function<String, String> lines() {
    Map<String, Checked> types = types();
    return line -> {
      int space = line.indexOf(' ');
      String name = space < 0 ? line : line.substring(0, space);
      Checked t = types.get(name);
      if (t == null) {
        return "crash no type " + name;
      }
      Value v;
      try {
        v = SchemaModes.single(Runner.unhex(space < 0 ? "" : line.substring(space + 1)));
      } catch (SchemaModes.NotOne e) {
        return e.line;
      }
      return roundtrip(t.type, t.codec, v);
    };
  }

  /**
   * Decodes {@code v} with the type, its rules and codecs, and encodes it again through the host
   * value: the typed codec decodes what the schema decoded and encodes it back, so both directions
   * of the codec run, then the type encodes that value.
   */
  private static <T> String roundtrip(SchemaType t, Codec<T> codec, Value v) {
    HausCodec<T> typed = HausCodec.of(t, codec.hostType());
    T host;
    try {
      host = typed.fromValue(v);
    } catch (HausException e) {
      return Runner.placed(e);
    }
    try {
      return "ok " + Haus.canonical(typed.toValue(host));
    } catch (RuntimeException e) {
      return "crash encoding failed: " + e;
    }
  }
}
