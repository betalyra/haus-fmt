package schema_test

import (
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

func TestParseDecimalStrict(t *testing.T) {
	ok := []string{"0", "-0", "19.90", "19.9", "1e5", "1e-5", "1e0", "-123.456e-78", "1e6144", strings.Repeat("9", 1000)}
	for _, s := range ok {
		d, err := schema.ParseDecimal(s)
		if err != nil {
			t.Errorf("ParseDecimal(%q) failed: %v", s, err)
			continue
		}
		if d.String() != s || d.IsZero() {
			t.Errorf("ParseDecimal(%q) = %q, zero=%v", s, d.String(), d.IsZero())
		}
	}
	// Exact haus spellings only: no normalizing.
	bad := []string{
		"", " 1", "1 ", "+1", ".5", "01", "-01", "1.",
		"1E5", "1E+05", "1e+5", "1e05", "1e-0", "1e+0",
		"1_000", "1.0_0", "1e1_0", "0xFF", "0xff", "0b101", "-0x1",
		"NaN", "Infinity", "1e6145", strings.Repeat("9", 1001),
	}
	for _, s := range bad {
		if _, err := schema.ParseDecimal(s); err == nil {
			t.Errorf("ParseDecimal(%q) succeeded, want error", s)
		}
	}
	// Equality keeps scale and notation.
	a := haus.Must(schema.ParseDecimal("19.90"))
	b := haus.Must(schema.ParseDecimal("19.9"))
	if a == b {
		t.Error("19.90 and 19.9 must not be equal")
	}
	z := haus.Must(schema.ParseDecimal("0"))
	nz := haus.Must(schema.ParseDecimal("-0"))
	if z == nz {
		t.Error("0 and -0 must not be equal")
	}
	// Zero value rejected on encode / marshal.
	var zero schema.Decimal
	if !zero.IsZero() || zero.String() != "" {
		t.Errorf("zero Decimal: %q, IsZero=%v", zero.String(), zero.IsZero())
	}
	if _, err := zero.Value(); err == nil {
		t.Error("zero Decimal.Value() succeeded")
	}
	if _, err := zero.MarshalText(); err == nil {
		t.Error("zero Decimal.MarshalText() succeeded")
	}
}

func TestParseTimeAndUuidStrict(t *testing.T) {
	// Date
	if d, err := schema.ParseDate("0000-02-29"); err != nil || d.String() != "0000-02-29" {
		t.Errorf("ParseDate(0000-02-29): %v, %v", d, err)
	}
	for _, bad := range []string{"2026-02-29", "1900-02-29", "2026-13-01", "20261109", ""} {
		if _, err := schema.ParseDate(bad); err == nil {
			t.Errorf("ParseDate(%q) succeeded", bad)
		}
	}

	// Time
	t1 := haus.Must(schema.ParseTime("14:30:00.250"))
	t2 := haus.Must(schema.ParseTime("14:30:00.25"))
	if t1 == t2 {
		t.Error("Time .250 and .25 must stay distinct")
	}
	for _, bad := range []string{"24:00:00", "23:59:60", "14:30", "14:30:00.1234567890"} {
		if _, err := schema.ParseTime(bad); err == nil {
			t.Errorf("ParseTime(%q) succeeded", bad)
		}
	}

	// DateTime
	if dt, err := schema.ParseDateTime("2026-11-09T14:30:00"); err != nil || dt.String() != "2026-11-09T14:30:00" {
		t.Errorf("ParseDateTime: %v, %v", dt, err)
	}
	for _, bad := range []string{"2026-11-09t14:30:00", "2026-11-09T14:30:00Z", "2026-11-09 14:30:00"} {
		if _, err := schema.ParseDateTime(bad); err == nil {
			t.Errorf("ParseDateTime(%q) succeeded", bad)
		}
	}

	// Instant
	i1 := haus.Must(schema.ParseInstant("2026-11-09T14:30:00Z"))
	i2 := haus.Must(schema.ParseInstant("2026-11-09T14:30:00+00:00"))
	if i1 == i2 {
		t.Error("Instant Z and +00:00 must stay distinct")
	}
	for _, bad := range []string{"2026-11-09T14:30:00-00:00", "2026-11-09T14:30:00", "2026-11-09T14:30:00+24:00", "2026-11-09t14:30:00z"} {
		if _, err := schema.ParseInstant(bad); err == nil {
			t.Errorf("ParseInstant(%q) succeeded", bad)
		}
	}

	// ZonedDateTime
	if z, err := schema.ParseZonedDateTime("2027-03-29T10:00:00+01:00[Foo/Bar]"); err != nil || z.String() != "2027-03-29T10:00:00+01:00[Foo/Bar]" {
		t.Errorf("ParseZonedDateTime: %v, %v", z, err)
	}
	for _, bad := range []string{"2024-01-01T00:00:00Z[Z]", "2027-03-29T10:00:00+01:00[Europe/../etc]", "2027-03-29T10:00:00+01:00[Europe/Lisbon][u-ca=iso8601]"} {
		if _, err := schema.ParseZonedDateTime(bad); err == nil {
			t.Errorf("ParseZonedDateTime(%q) succeeded", bad)
		}
	}

	// Duration
	d1 := haus.Must(schema.ParseDuration("PT0S"))
	d2 := haus.Must(schema.ParseDuration("PT0.000S"))
	if d1 == d2 {
		t.Error("Duration PT0S and PT0.000S must stay distinct")
	}
	for _, bad := range []string{"P", "PT", "P01D", "P1DT0S", "-PT0S", "-PT0.0S"} {
		if _, err := schema.ParseDuration(bad); err == nil {
			t.Errorf("ParseDuration(%q) succeeded", bad)
		}
	}

	// YearMonth
	if ym, err := schema.ParseYearMonth("0000-01"); err != nil || ym.String() != "0000-01" {
		t.Errorf("ParseYearMonth: %v, %v", ym, err)
	}
	for _, bad := range []string{"2026-13", "2026-00", "2026-11-01"} {
		if _, err := schema.ParseYearMonth(bad); err == nil {
			t.Errorf("ParseYearMonth(%q) succeeded", bad)
		}
	}

	// TimeZone
	if tz, err := schema.ParseTimeZone("Foo/Bar"); err != nil || tz.String() != "Foo/Bar" {
		t.Errorf("ParseTimeZone: %v, %v", tz, err)
	}
	for _, bad := range []string{"Z", "z", "-00:00", "Europe//Lisbon", ""} {
		if _, err := schema.ParseTimeZone(bad); err == nil {
			t.Errorf("ParseTimeZone(%q) succeeded", bad)
		}
	}

	// UUID: exact lowercase RFC 9562 only, no normalizing.
	for _, ok := range []string{
		"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57",
		"00000000-0000-0000-0000-000000000000",
		"ffffffff-ffff-ffff-ffff-ffffffffffff",
	} {
		u, err := schema.ParseUUID(ok)
		if err != nil || u.String() != ok || u.IsZero() {
			t.Errorf("ParseUUID(%q): %v, %v", ok, u, err)
		}
	}
	for _, bad := range []string{
		"0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57",
		"{0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57}",
		"0190c7a85b6e7d3f9a416c2e8f1b0d57",
		"",
	} {
		if _, err := schema.ParseUUID(bad); err == nil {
			t.Errorf("ParseUUID(%q) succeeded", bad)
		}
	}
}

func TestHostCodecsRoundTripAndZeroRejection(t *testing.T) {
	s := mustSchema(t, `
import std/time (Date, Time, DateTime, Instant, ZonedDateTime, Duration, YearMonth, TimeZone)
import std/uuid (Uuid)
type D = Decimal
type Dt = Date
type Tm = Time
type DT = DateTime
type In = Instant
type ZDT = ZonedDateTime
type Dur = Duration
type YM = YearMonth
type TZ = TimeZone
type U = Uuid
`, schema.WithCodec(
		schema.DecimalCodec,
		schema.DateCodec,
		schema.TimeCodec,
		schema.DateTimeCodec,
		schema.InstantCodec,
		schema.ZonedDateTimeCodec,
		schema.DurationCodec,
		schema.YearMonthCodec,
		schema.TimeZoneCodec,
		schema.UUIDCodec,
	))

	// Decimal keeps exact spelling.
	d, err := schema.Decode[schema.Decimal](mustType(t, s, "D"), []byte("19.90"))
	if err != nil || d.String() != "19.90" {
		t.Fatalf("Decode Decimal: %v, %v", d, err)
	}
	v, err := schema.EncodeFrom(mustType(t, s, "D"), d)
	if err != nil || haus.Canonical(v) != "19.90" {
		t.Fatalf("EncodeFrom Decimal: %v, %v", v, err)
	}
	if _, err := schema.EncodeFrom(mustType(t, s, "D"), schema.Decimal{}); err == nil {
		t.Error("EncodeFrom zero Decimal succeeded")
	}

	// Instant keeps +00:00 and .250 losslessly.
	inst, err := schema.Decode[schema.Instant](mustType(t, s, "In"), []byte(`Instant("2026-11-09T14:30:00.250+00:00")`))
	if err != nil || inst.String() != "2026-11-09T14:30:00.250+00:00" {
		t.Fatalf("Decode Instant: %v, %v", inst, err)
	}
	v, err = schema.EncodeFrom(mustType(t, s, "In"), inst)
	if err != nil || haus.Canonical(v) != `Instant("2026-11-09T14:30:00.250+00:00")` {
		t.Fatalf("EncodeFrom Instant: %v, %v", v, err)
	}
	if _, err := schema.EncodeFrom(mustType(t, s, "In"), schema.Instant{}); err == nil {
		t.Error("EncodeFrom zero Instant succeeded")
	}

	// UUID round-trips losslessly.
	u, err := schema.Decode[schema.UUID](mustType(t, s, "Uuid"), []byte(`Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")`))
	if err != nil || u.String() != "0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57" {
		t.Fatalf("Decode UUID: %v, %v", u, err)
	}
	v, err = schema.EncodeFrom(mustType(t, s, "Uuid"), u)
	if err != nil || haus.Canonical(v) != `Uuid("0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57")` {
		t.Fatalf("EncodeFrom UUID: %v, %v", v, err)
	}

	// Text marshaling round-trips via encoding/json.
	raw, err := json.Marshal(u)
	if err != nil || string(raw) != `"0190c7a8-5b6e-7d3f-9a41-6c2e8f1b0d57"` {
		t.Fatalf("Marshal UUID: %s, %v", raw, err)
	}
	var u2 schema.UUID
	if err := json.Unmarshal(raw, &u2); err != nil || u2 != u {
		t.Fatalf("Unmarshal UUID: %v, %v", u2, err)
	}
	if err := json.Unmarshal([]byte(`"0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57"`), &u2); err == nil {
		t.Error("Unmarshal uppercase UUID succeeded")
	}

	// Opt-in lossy InstantTime codec remains available.
	sLossy := mustSchema(t, "import std/time (Instant)\ntype In = Instant", schema.WithCodec(schema.InstantTime))
	tm, err := schema.Decode[time.Time](mustType(t, sLossy, "In"), []byte(`Instant("2026-11-09T14:30:00.250+00:00")`))
	if err != nil {
		t.Fatalf("InstantTime decode: %v", err)
	}
	v, err = schema.EncodeFrom(mustType(t, sLossy, "In"), tm)
	if err != nil || haus.Canonical(v) != `Instant("2026-11-09T14:30:00.25Z")` {
		t.Fatalf("InstantTime encode: %v, %v", v, err)
	}
	// Verify zero-value encode error code is cannot-encode.
	_, err = schema.EncodeFrom(mustType(t, s, "Uuid"), schema.UUID{})
	var he *haus.Error
	if !errors.As(err, &he) || he.Code != haus.CodeCannotEncode {
		t.Errorf("zero UUID encode err = %v, want cannot-encode", err)
	}
}
