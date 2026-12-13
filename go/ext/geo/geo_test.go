package geo_test

import (
	"errors"
	"math"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/ext/geo"
	"github.com/betalyra/haus-fmt/go/schema"
)

func types(t *testing.T) (latLng, bbox schema.Type) {
	t.Helper()
	s, err := schema.Parse([]byte("import @haus-fmt/geo@1 (LatLng, BBox)"), schema.WithCodec(geo.LatLngCodec, geo.BBoxCodec))
	if err != nil {
		t.Fatal(err)
	}
	latLng, _ = s.Type("LatLng")
	bbox, _ = s.Type("BBox")
	return latLng, bbox
}

// TestCodecs: the codecs give host values to what the schema decoded, and
// encode them back, negative zero kept.
func TestCodecs(t *testing.T) {
	_, bbox := types(t)
	v, err := haus.Parse([]byte("BBox(LatLng(38.69, -9.23), LatLng(38.8, -0))"))
	if err != nil {
		t.Fatal(err)
	}
	got, err := schema.DecodeAs[geo.BBox](bbox, v)
	want := geo.BBox{SW: geo.LatLng{Lat: 38.69, Lng: -9.23}, NE: geo.LatLng{Lat: 38.8, Lng: math.Copysign(0, -1)}}
	if err != nil || got != want || !math.Signbit(got.NE.Lng) {
		t.Fatalf("got %v, %v", got, err)
	}
	back, err := schema.EncodeFrom(bbox, got)
	if err != nil || haus.Canonical(back) != "BBox(LatLng(38.69,-9.23),LatLng(38.8,-0))" {
		t.Fatalf("encoded %v, %v", back, err)
	}
}

// TestEncodeChecksTheRules: a host value the rules reject is cannot-encode,
// from the schema's check of the value the codec gives (spec §13.4).
func TestEncodeChecksTheRules(t *testing.T) {
	latLng, bbox := types(t)
	for _, p := range []geo.LatLng{{Lat: math.NaN()}, {Lng: 181}, {Lat: math.Inf(1)}} {
		_, err := schema.EncodeFrom(latLng, p)
		var e *haus.Error
		if !errors.As(err, &e) || e.Code != haus.CodeCannotEncode {
			t.Errorf("%v: got %v", p, err)
		}
	}
	_, err := schema.EncodeFrom(bbox, geo.BBox{SW: geo.LatLng{Lat: 1}, NE: geo.LatLng{Lat: 0}})
	var e *haus.Error
	if !errors.As(err, &e) || e.Code != haus.CodeCannotEncode {
		t.Errorf("a box upside down: got %v", err)
	}
}
