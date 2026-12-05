package org.hausfmt.ext;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.util.Map;
import java.util.stream.Stream;
import org.hausfmt.ErrorCode;
import org.hausfmt.Haus;
import org.hausfmt.HausCodec;
import org.hausfmt.HausException;
import org.hausfmt.Schema;
import org.hausfmt.ext.geo.BBox;
import org.hausfmt.ext.geo.GeoCodecs;
import org.hausfmt.ext.geo.LatLng;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

/** The official package @haus-fmt/geo: the rules in its schema and its codecs. */
class GeoTest {
  private static final Schema GEO = Schema.parse("import @haus-fmt/geo@1 (LatLng, BBox)")
      .withCodec(GeoCodecs.LATLNG, GeoCodecs.BBOX);
  private static final HausCodec<LatLng> POINTS = GEO.codec("LatLng", LatLng.class);
  private static final HausCodec<BBox> BOXES = GEO.codec("BBox", BBox.class);

  private static HausException fails(ErrorCode code, org.junit.jupiter.api.function.Executable e) {
    HausException x = assertThrows(HausException.class, e);
    assertEquals(code, x.code(), x.getMessage());
    return x;
  }

  @Test
  void encodeChecksTheRule() {
    fails(ErrorCode.CANNOT_ENCODE, () -> POINTS.toValue(new LatLng(Double.NaN, 0)));
    fails(ErrorCode.CANNOT_ENCODE, () -> POINTS.toValue(new LatLng(0, 181)));
    fails(ErrorCode.CANNOT_ENCODE, () -> BOXES.toValue(new BBox(new LatLng(1, 0), new LatLng(0, 0))));
  }

  @Test
  void negativeZeroIsKept() {
    assertEquals("LatLng(-0,0)", Haus.canonical(POINTS.toValue(new LatLng(-0.0, 0))));
    assertEquals(new LatLng(-0.0, 0), POINTS.decode("LatLng(-0, 0)"));
  }

  @Test
  void floatsAreWrittenInTheirOneSpelling() {
    assertEquals("LatLng(38.8,-9.09)", Haus.canonical(POINTS.toValue(new LatLng(38.80, -9.09))));
    assertEquals("LatLng(1e-7,5e-324)", Haus.canonical(POINTS.toValue(new LatLng(1e-7, Double.MIN_VALUE))));
  }

  @Test
  void rejectionsSayWhy() {
    // A rule's rejection, rule-rejected (rules.md §9.5), with the type whose rule it is and the
    // failing condition's message.
    HausException e = fails(ErrorCode.RULE_REJECTED, () -> BOXES.decode("BBox(LatLng(10, 0), LatLng(-0, 1))"));
    assertEquals("the south edge is north of the north edge", e.reason());
    assertEquals(GeoCodecs.BBOX_ID, e.type());
    e = fails(ErrorCode.RULE_REJECTED, () -> POINTS.decode("LatLng(0, -180.5)"));
    assertEquals("the longitude is not between -180 and 180", e.reason());
    assertEquals(GeoCodecs.LATLNG_ID, e.type());
    // A corner of a BBox: the rule of LatLng, at the corner.
    e = fails(ErrorCode.RULE_REJECTED, () -> BOXES.decode("BBox(LatLng(0, -180.5), LatLng(1, 1))"));
    assertEquals(GeoCodecs.LATLNG_ID, e.type());
    assertEquals("$[0]", e.path());
  }
}
