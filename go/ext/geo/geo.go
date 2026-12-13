// Package geo has codecs that give the types of the official package
// @haus-fmt/geo (extensions/geo) Go host types: LatLng, a point, and BBox,
// a box, in degrees of WGS 84, latitude first.
//
// The package itself is built into package schema (spec/packages.md §3),
// its rules with it: every compile checks the rules in its schema.haus on
// the decoded floats, −90 ≤ lat ≤ 90 and −180 ≤ lng ≤ 180, so NaN and the
// infinities are rejected, and a box's south edge is not north of its north
// edge, whatever codecs are set. These codecs only choose the host type.
// They run after the schema's check, rules included, and encoding checks the
// value a codec gives against the schema, so a host value the rules reject
// is cannot-encode ([schema.EncodeFrom]). Negative zero is kept, and nothing
// is normalised.
package geo

import (
	"errors"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// The ids of the package's types (spec §13.3).
const (
	LatLngID = "@haus-fmt/geo@1#LatLng"
	BBoxID   = "@haus-fmt/geo@1#BBox"
)

// LatLng is a point: LatLng(38.7223, -9.1393) is Lisbon.
type LatLng struct {
	Lat, Lng float64
}

// BBox is a box from its south-west corner SW to its north-east corner NE.
// A box with SW.Lng > NE.Lng crosses the antimeridian.
type BBox struct {
	SW, NE LatLng
}

// LatLngCodec is the codec for LatLng, with the host type [LatLng].
var LatLngCodec = schema.NewCodec(LatLngID, decodeLatLng, encodeLatLng)

// BBoxCodec is the codec for BBox, with the host type [BBox].
var BBoxCodec = schema.NewCodec(BBoxID, decodeBBox, encodeBBox)

// errShape is for a value of another shape than the type's, which the
// schema's check never gives a codec.
var errShape = errors.New("not a value of the type")

func decodeLatLng(v haus.Value) (LatLng, error) {
	x, ok := v.(haus.Variant)
	if !ok || x.Len() != 2 {
		return LatLng{}, errShape
	}
	lat, ok1 := float(x.Arg(0))
	lng, ok2 := float(x.Arg(1))
	if !ok1 || !ok2 {
		return LatLng{}, errShape
	}
	return LatLng{lat, lng}, nil
}

func encodeLatLng(p LatLng) (haus.Value, error) {
	return haus.NewVariant(haus.MustTag("LatLng"), haus.FloatValue(p.Lat), haus.FloatValue(p.Lng))
}

func decodeBBox(v haus.Value) (BBox, error) {
	x, ok := v.(haus.Variant)
	if !ok || x.Len() != 2 {
		return BBox{}, errShape
	}
	sw, err := decodeLatLng(x.Arg(0))
	if err != nil {
		return BBox{}, err
	}
	ne, err := decodeLatLng(x.Arg(1))
	if err != nil {
		return BBox{}, err
	}
	return BBox{sw, ne}, nil
}

func encodeBBox(b BBox) (haus.Value, error) {
	sw, err := encodeLatLng(b.SW)
	if err != nil {
		return nil, err
	}
	ne, err := encodeLatLng(b.NE)
	if err != nil {
		return nil, err
	}
	return haus.NewVariant(haus.MustTag("BBox"), sw, ne)
}

// float is a decoded Float64 that the rules accept: a number in its one
// spelling, which reads back to the same float (NaN and the infinities are
// tags, which the rules reject).
func float(v haus.Value) (float64, bool) {
	n, ok := v.(haus.Number)
	if !ok {
		return 0, false
	}
	return n.Float64()
}
