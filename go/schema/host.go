package schema

import (
	"fmt"

	haus "github.com/betalyra/haus-fmt/go"
)

// Default lossless host types for haus scalars whose values are exact text
// (spec §13.4): [Decimal], the eight std/time types ([Date], [Time],
// [DateTime], [Instant], [ZonedDateTime], [Duration], [YearMonth],
// [TimeZone]), and [UUID] (wrapped until Go 1.28 makes stdlib uuid available
// at the module's minimum Go version).
//
// Each type is a distinct struct holding an unexported string, so values
// cannot be fabricated from untyped string constants or mixed across types,
// and Go's == agrees with haus equality (spec §2: "19.90" != "19.9",
// "Z" != "+00:00", ".250" != ".25"). Each Parse constructor accepts exact
// haus spellings only, with no normalizing.

// Decimal is a lossless prelude#Decimal value kept as its exact normalized
// haus literal (spec §2, §3): scale, notation, and -0 are preserved.
// The zero Decimal holds no value ([Decimal.IsZero]).
type Decimal struct{ text string }

// ParseDecimal validates that text is an exact normalized haus Decimal
// literal within the default number limits (spec §2, §3, §7). It does not
// normalize: spellings such as "1E+05", "1e+5", "1e05", "1e-0", "1_000",
// "0xFF", or "0b101" are rejected.
func ParseDecimal(text string) (Decimal, error) {
	n, err := haus.ParseNumber(text)
	if err != nil {
		return Decimal{}, err
	}
	if n.String() != text {
		return Decimal{}, newError(haus.CodeInvalidNumber, "%q is not a normalized haus Decimal literal (got %q)", text, n.String())
	}
	return Decimal{text: text}, nil
}

// String returns the exact haus Decimal literal, or "" for the zero Decimal.
func (d Decimal) String() string { return d.text }

// IsZero reports whether d is the zero Decimal, which holds no value.
func (d Decimal) IsZero() bool { return d.text == "" }

// Value returns d as a [haus.Number]. It fails with cannot-encode on the
// zero Decimal.
func (d Decimal) Value() (haus.Value, error) {
	if d.IsZero() {
		return nil, newError(haus.CodeCannotEncode, "the zero Decimal holds no value")
	}
	return haus.ParseNumber(d.text)
}

// MarshalText implements [encoding.TextMarshaler].
func (d Decimal) MarshalText() ([]byte, error) {
	if d.IsZero() {
		return nil, newError(haus.CodeCannotEncode, "the zero Decimal holds no value")
	}
	return []byte(d.text), nil
}

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseDecimal].
func (d *Decimal) UnmarshalText(text []byte) error {
	v, err := ParseDecimal(string(text))
	if err != nil {
		return err
	}
	*d = v
	return nil
}

// Date is a lossless std/time#Date value (RFC 3339 full-date, years 0000–9999).
// The zero Date holds no value ([Date.IsZero]).
type Date struct{ text string }

// ParseDate validates text against std/time#Date's rule (exact spelling only).
func ParseDate(text string) (Date, error) {
	if err := CheckTime("Date", text); err != nil {
		return Date{}, err
	}
	return Date{text: text}, nil
}

// String returns the exact haus Date spelling, or "" for the zero Date.
func (d Date) String() string { return d.text }

// IsZero reports whether d is the zero Date, which holds no value.
func (d Date) IsZero() bool { return d.text == "" }

// Value returns d as a Date(String) variant. It fails with cannot-encode on the zero Date.
func (d Date) Value() (haus.Value, error) { return taggedHostValue("Date", d.text) }

// MarshalText implements [encoding.TextMarshaler].
func (d Date) MarshalText() ([]byte, error) { return marshalHostText("Date", d.text) }

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseDate].
func (d *Date) UnmarshalText(b []byte) error {
	v, err := ParseDate(string(b))
	if err == nil {
		*d = v
	}
	return err
}

// Time is a lossless std/time#Time value (RFC 3339 partial-time, exact spelling).
// The zero Time holds no value ([Time.IsZero]).
type Time struct{ text string }

// ParseTime validates text against std/time#Time's rule (exact spelling only).
func ParseTime(text string) (Time, error) {
	if err := CheckTime("Time", text); err != nil {
		return Time{}, err
	}
	return Time{text: text}, nil
}

// String returns the exact haus Time spelling, or "" for the zero Time.
func (t Time) String() string { return t.text }

// IsZero reports whether t is the zero Time, which holds no value.
func (t Time) IsZero() bool { return t.text == "" }

// Value returns t as a Time(String) variant. It fails with cannot-encode on the zero Time.
func (t Time) Value() (haus.Value, error) { return taggedHostValue("Time", t.text) }

// MarshalText implements [encoding.TextMarshaler].
func (t Time) MarshalText() ([]byte, error) { return marshalHostText("Time", t.text) }

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseTime].
func (t *Time) UnmarshalText(b []byte) error {
	v, err := ParseTime(string(b))
	if err == nil {
		*t = v
	}
	return err
}

// DateTime is a lossless std/time#DateTime value (RFC 3339 date-time without
// offset, exact spelling). The zero DateTime holds no value ([DateTime.IsZero]).
type DateTime struct{ text string }

// ParseDateTime validates text against std/time#DateTime's rule (exact spelling only).
func ParseDateTime(text string) (DateTime, error) {
	if err := CheckTime("DateTime", text); err != nil {
		return DateTime{}, err
	}
	return DateTime{text: text}, nil
}

// String returns the exact haus DateTime spelling, or "" for the zero DateTime.
func (d DateTime) String() string { return d.text }

// IsZero reports whether d is the zero DateTime, which holds no value.
func (d DateTime) IsZero() bool { return d.text == "" }

// Value returns d as a DateTime(String) variant. It fails with cannot-encode on the zero DateTime.
func (d DateTime) Value() (haus.Value, error) { return taggedHostValue("DateTime", d.text) }

// MarshalText implements [encoding.TextMarshaler].
func (d DateTime) MarshalText() ([]byte, error) { return marshalHostText("DateTime", d.text) }

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseDateTime].
func (d *DateTime) UnmarshalText(b []byte) error {
	v, err := ParseDateTime(string(b))
	if err == nil {
		*d = v
	}
	return err
}

// Instant is a lossless std/time#Instant value (RFC 3339 date-time with offset,
// exact spelling kept: Z and +00:00 stay distinct, trailing fraction zeros kept).
// For an opt-in lossy conversion to time.Time, see [InstantTime].
// The zero Instant holds no value ([Instant.IsZero]).
type Instant struct{ text string }

// ParseInstant validates text against std/time#Instant's rule (exact spelling only).
func ParseInstant(text string) (Instant, error) {
	if err := CheckTime("Instant", text); err != nil {
		return Instant{}, err
	}
	return Instant{text: text}, nil
}

// String returns the exact haus Instant spelling, or "" for the zero Instant.
func (i Instant) String() string { return i.text }

// IsZero reports whether i is the zero Instant, which holds no value.
func (i Instant) IsZero() bool { return i.text == "" }

// Value returns i as an Instant(String) variant. It fails with cannot-encode on the zero Instant.
func (i Instant) Value() (haus.Value, error) { return taggedHostValue("Instant", i.text) }

// MarshalText implements [encoding.TextMarshaler].
func (i Instant) MarshalText() ([]byte, error) { return marshalHostText("Instant", i.text) }

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseInstant].
func (i *Instant) UnmarshalText(b []byte) error {
	v, err := ParseInstant(string(b))
	if err == nil {
		*i = v
	}
	return err
}

// ZonedDateTime is a lossless std/time#ZonedDateTime value (RFC 9557 instant
// with one syntactic [zone], exact spelling kept).
// The zero ZonedDateTime holds no value ([ZonedDateTime.IsZero]).
type ZonedDateTime struct{ text string }

// ParseZonedDateTime validates text against std/time#ZonedDateTime's rule (exact spelling only).
func ParseZonedDateTime(text string) (ZonedDateTime, error) {
	if err := CheckTime("ZonedDateTime", text); err != nil {
		return ZonedDateTime{}, err
	}
	return ZonedDateTime{text: text}, nil
}

// String returns the exact haus ZonedDateTime spelling, or "" for the zero ZonedDateTime.
func (z ZonedDateTime) String() string { return z.text }

// IsZero reports whether z is the zero ZonedDateTime, which holds no value.
func (z ZonedDateTime) IsZero() bool { return z.text == "" }

// Value returns z as a ZonedDateTime(String) variant. It fails with cannot-encode on the zero ZonedDateTime.
func (z ZonedDateTime) Value() (haus.Value, error) { return taggedHostValue("ZonedDateTime", z.text) }

// MarshalText implements [encoding.TextMarshaler].
func (z ZonedDateTime) MarshalText() ([]byte, error) { return marshalHostText("ZonedDateTime", z.text) }

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseZonedDateTime].
func (z *ZonedDateTime) UnmarshalText(b []byte) error {
	v, err := ParseZonedDateTime(string(b))
	if err == nil {
		*z = v
	}
	return err
}

// Duration is a lossless std/time#Duration value (ISO 8601 duration in its
// haus spelling). The zero Duration holds no value ([Duration.IsZero]).
type Duration struct{ text string }

// ParseDuration validates text against std/time#Duration's rule (exact spelling only).
func ParseDuration(text string) (Duration, error) {
	if err := CheckTime("Duration", text); err != nil {
		return Duration{}, err
	}
	return Duration{text: text}, nil
}

// String returns the exact haus Duration spelling, or "" for the zero Duration.
func (d Duration) String() string { return d.text }

// IsZero reports whether d is the zero Duration, which holds no value.
func (d Duration) IsZero() bool { return d.text == "" }

// Value returns d as a Duration(String) variant. It fails with cannot-encode on the zero Duration.
func (d Duration) Value() (haus.Value, error) { return taggedHostValue("Duration", d.text) }

// MarshalText implements [encoding.TextMarshaler].
func (d Duration) MarshalText() ([]byte, error) { return marshalHostText("Duration", d.text) }

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseDuration].
func (d *Duration) UnmarshalText(b []byte) error {
	v, err := ParseDuration(string(b))
	if err == nil {
		*d = v
	}
	return err
}

// YearMonth is a lossless std/time#YearMonth value (YYYY-MM, years 0000–9999).
// The zero YearMonth holds no value ([YearMonth.IsZero]).
type YearMonth struct{ text string }

// ParseYearMonth validates text against std/time#YearMonth's rule (exact spelling only).
func ParseYearMonth(text string) (YearMonth, error) {
	if err := CheckTime("YearMonth", text); err != nil {
		return YearMonth{}, err
	}
	return YearMonth{text: text}, nil
}

// String returns the exact haus YearMonth spelling, or "" for the zero YearMonth.
func (y YearMonth) String() string { return y.text }

// IsZero reports whether y is the zero YearMonth, which holds no value.
func (y YearMonth) IsZero() bool { return y.text == "" }

// Value returns y as a YearMonth(String) variant. It fails with cannot-encode on the zero YearMonth.
func (y YearMonth) Value() (haus.Value, error) { return taggedHostValue("YearMonth", y.text) }

// MarshalText implements [encoding.TextMarshaler].
func (y YearMonth) MarshalText() ([]byte, error) { return marshalHostText("YearMonth", y.text) }

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseYearMonth].
func (y *YearMonth) UnmarshalText(b []byte) error {
	v, err := ParseYearMonth(string(b))
	if err == nil {
		*y = v
	}
	return err
}

// TimeZone is a lossless std/time#TimeZone value (syntactic IANA zone name or
// ±hh:mm offset). The zero TimeZone holds no value ([TimeZone.IsZero]).
type TimeZone struct{ text string }

// ParseTimeZone validates text against std/time#TimeZone's rule (exact spelling only).
func ParseTimeZone(text string) (TimeZone, error) {
	if err := CheckTime("TimeZone", text); err != nil {
		return TimeZone{}, err
	}
	return TimeZone{text: text}, nil
}

// String returns the exact haus TimeZone spelling, or "" for the zero TimeZone.
func (z TimeZone) String() string { return z.text }

// IsZero reports whether z is the zero TimeZone, which holds no value.
func (z TimeZone) IsZero() bool { return z.text == "" }

// Value returns z as a TimeZone(String) variant. It fails with cannot-encode on the zero TimeZone.
func (z TimeZone) Value() (haus.Value, error) { return taggedHostValue("TimeZone", z.text) }

// MarshalText implements [encoding.TextMarshaler].
func (z TimeZone) MarshalText() ([]byte, error) { return marshalHostText("TimeZone", z.text) }

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseTimeZone].
func (z *TimeZone) UnmarshalText(b []byte) error {
	v, err := ParseTimeZone(string(b))
	if err == nil {
		*z = v
	}
	return err
}

// UUID is a lossless std/uuid#Uuid value (RFC 9562 lowercase 8-4-4-4-12 text).
// It stays a distinct struct wrapper until Go 1.28 makes stdlib uuid available
// at the module's minimum Go version. The zero UUID holds no value ([UUID.IsZero]).
type UUID struct{ text string }

// ParseUUID validates text against std/uuid#Uuid's rule (exact lowercase
// 8-4-4-4-12 hex spelling only, no normalizing).
func ParseUUID(text string) (UUID, error) {
	if err := CheckUUID(text); err != nil {
		return UUID{}, err
	}
	return UUID{text: text}, nil
}

// String returns the exact haus UUID spelling, or "" for the zero UUID.
func (u UUID) String() string { return u.text }

// IsZero reports whether u is the zero UUID, which holds no value.
func (u UUID) IsZero() bool { return u.text == "" }

// Value returns u as a Uuid(String) variant. It fails with cannot-encode on the zero UUID.
func (u UUID) Value() (haus.Value, error) { return taggedHostValue("Uuid", u.text) }

// MarshalText implements [encoding.TextMarshaler].
func (u UUID) MarshalText() ([]byte, error) { return marshalHostText("Uuid", u.text) }

// UnmarshalText implements [encoding.TextUnmarshaler] with [ParseUUID].
func (u *UUID) UnmarshalText(b []byte) error {
	v, err := ParseUUID(string(b))
	if err == nil {
		*u = v
	}
	return err
}

func taggedHostValue(tag, text string) (haus.Value, error) {
	if text == "" {
		return nil, newError(haus.CodeCannotEncode, "the zero %s holds no value", tag)
	}
	s, err := haus.NewString(text)
	if err != nil {
		return nil, err
	}
	return haus.NewVariant(haus.MustTag(tag), s)
}

func marshalHostText(name, text string) ([]byte, error) {
	if text == "" {
		return nil, newError(haus.CodeCannotEncode, "the zero %s holds no value", name)
	}
	return []byte(text), nil
}

func decodeTaggedHost[T any](tag string, parse func(string) (T, error)) func(haus.Value) (T, error) {
	return func(v haus.Value) (T, error) {
		var zero T
		x, ok := v.(haus.Variant)
		if !ok || x.Tag().String() != tag || x.Len() != 1 {
			return zero, fmt.Errorf("expected %s(String)", tag)
		}
		s, ok := x.Arg(0).(haus.String)
		if !ok {
			return zero, fmt.Errorf("expected %s(String)", tag)
		}
		return parse(s.String())
	}
}

// Lossless codecs mapping prelude#Decimal, std/time's eight types, and
// std/uuid#Uuid to their distinct wrapper structs above.
var (
	DecimalCodec = NewCodec("prelude#Decimal",
		func(v haus.Value) (Decimal, error) {
			n, ok := v.(haus.Number)
			if !ok {
				return Decimal{}, fmt.Errorf("expected a Decimal number")
			}
			return ParseDecimal(n.String())
		},
		func(d Decimal) (haus.Value, error) { return d.Value() })

	DateCodec          = NewCodec("std/time#Date", decodeTaggedHost("Date", ParseDate), func(x Date) (haus.Value, error) { return x.Value() })
	TimeCodec          = NewCodec("std/time#Time", decodeTaggedHost("Time", ParseTime), func(x Time) (haus.Value, error) { return x.Value() })
	DateTimeCodec      = NewCodec("std/time#DateTime", decodeTaggedHost("DateTime", ParseDateTime), func(x DateTime) (haus.Value, error) { return x.Value() })
	InstantCodec       = NewCodec("std/time#Instant", decodeTaggedHost("Instant", ParseInstant), func(x Instant) (haus.Value, error) { return x.Value() })
	ZonedDateTimeCodec = NewCodec("std/time#ZonedDateTime", decodeTaggedHost("ZonedDateTime", ParseZonedDateTime), func(x ZonedDateTime) (haus.Value, error) { return x.Value() })
	DurationCodec      = NewCodec("std/time#Duration", decodeTaggedHost("Duration", ParseDuration), func(x Duration) (haus.Value, error) { return x.Value() })
	YearMonthCodec     = NewCodec("std/time#YearMonth", decodeTaggedHost("YearMonth", ParseYearMonth), func(x YearMonth) (haus.Value, error) { return x.Value() })
	TimeZoneCodec      = NewCodec("std/time#TimeZone", decodeTaggedHost("TimeZone", ParseTimeZone), func(x TimeZone) (haus.Value, error) { return x.Value() })
	UUIDCodec          = NewCodec("std/uuid#Uuid", decodeTaggedHost("Uuid", ParseUUID), func(x UUID) (haus.Value, error) { return x.Value() })
)
