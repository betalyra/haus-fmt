// Package uuid has a codec that gives the type of the official package
// @haus-fmt/uuid (extensions/uuid) a Go host type: Uuid, a universally
// unique identifier, Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57").
//
// The package itself and its rule are built into package schema
// (spec/packages.md §3, §6): every compile checks the rule rfc9562, the text
// form of RFC 9562 in lowercase (extensions/uuid/profiles/rfc9562.md), 32
// digits 0–9, a–f in groups 8-4-4-4-12, joined by hyphens, whatever codecs
// are set. Any version and variant is accepted, the nil and the max UUID
// too. The text is the UUID's one spelling, so the codec keeps the value; it
// checks the rule again when it encodes a host value.
package uuid

import (
	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// ID is the id of the package's type Uuid (spec §13.3).
const ID = "@haus-fmt/uuid@1#Uuid"

// UUID is a UUID as its text: 0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57.
type UUID string

// Rfc9562 is the codec for Uuid, with the host type [UUID]: the text.
var Rfc9562 = schema.NewCodec(ID, decodeUUID, encodeUUID)

// rejected says what the rule takes; it doesn't quote the text, which can be anything.
const rejected = "not a UUID of the rule rfc9562: 32 digits 0–9, a–f in groups of 8-4-4-4-12, joined by hyphens"

func decodeUUID(v haus.Value) (UUID, error) {
	x, ok := v.(haus.Variant)
	if !ok || x.Tag().String() != "Uuid" || x.Len() != 1 {
		return "", &haus.Error{Code: haus.CodeCodecRejected, Message: "expected Uuid(text)"}
	}
	text, ok := x.Arg(0).(haus.String)
	if !ok || !Valid(text.String()) {
		return "", &haus.Error{Code: haus.CodeCodecRejected, Message: rejected}
	}
	return UUID(text.String()), nil
}

func encodeUUID(u UUID) (haus.Value, error) {
	if !Valid(string(u)) {
		return nil, &haus.Error{Code: haus.CodeCannotEncode, Message: rejected}
	}
	return haus.NewVariant(haus.MustTag("Uuid"), haus.Must(haus.NewString(string(u))))
}

// Valid reports whether the rule rfc9562 accepts s: 36 bytes, hyphens at 8,
// 13, 18 and 23, and 0–9, a–f everywhere else ([schema.ValidUUID]).
func Valid(s string) bool { return schema.ValidUUID(s) }
