package main

// Codecs: the application chooses Go types for named haus types. Each one
// takes the value the schema decoded, after the schema's rules (the
// packages' included) have run, and encodes back to it, so the haus text never
// changes (spec §13.4).

import (
	"errors"
	"fmt"
	"math/big"
	"strings"
	"time"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/ext/geo"
	"github.com/betalyra/haus-fmt/go/ext/money"
	"github.com/betalyra/haus-fmt/go/schema"
)

// Amount is integer cents, as payment APIs want them.
type Amount struct {
	Cents *big.Int
	// Currency is an ISO 4217 code: three letters A–Z.
	Currency string
}

// cents: Money(44.40, EUR) ↔ Amount{4440, "EUR"}. More than 2 decimal
// places is an error; the currency is checked by the rule in @haus-fmt/money's
// schema, built in, before the codec runs.
var cents = schema.NewCodec(money.MoneyID,
	func(v haus.Value) (Amount, error) {
		m, err := money.MoneyCodec.Decode(v)
		if err != nil {
			return Amount{}, err
		}
		amount := m.(money.Money)
		r, _ := new(big.Rat).SetString(amount.Amount.String())
		r.Mul(r, big.NewRat(100, 1))
		if !r.IsInt() {
			return Amount{}, fmt.Errorf("%s has more than 2 decimal places", amount.Amount)
		}
		return Amount{Cents: r.Num(), Currency: string(amount.Currency)}, nil
	},
	func(a Amount) (haus.Value, error) {
		n, err := haus.ParseNumber(decimal(a.Cents, 2))
		if err != nil {
			return nil, err
		}
		return money.MoneyCodec.Encode(money.Money{Amount: n, Currency: money.Currency(a.Currency)})
	})

// decimal writes n / 10^scale with scale decimal places: 4440 → 44.40.
func decimal(n *big.Int, scale int) string {
	digits := new(big.Int).Abs(n).String()
	if len(digits) <= scale {
		digits = strings.Repeat("0", scale-len(digits)+1) + digits
	}
	sign := ""
	if n.Sign() < 0 {
		sign = "-"
	}
	return sign + digits[:len(digits)-scale] + "." + digits[len(digits)-scale:]
}

// geoJSON is GeoJSON order: LatLng(38.7223, -9.1393) ↔ [-9.1393, 38.7223].
// The swap happens here, once; @haus-fmt/geo's rules are in its schema,
// built in, and run first.
var geoJSON = schema.NewCodec(geo.LatLngID,
	func(v haus.Value) ([2]float64, error) {
		p, err := geo.LatLngCodec.Decode(v)
		if err != nil {
			return [2]float64{}, err
		}
		return [2]float64{p.(geo.LatLng).Lng, p.(geo.LatLng).Lat}, nil
	},
	func(lngLat [2]float64) (haus.Value, error) {
		return geo.LatLngCodec.Encode(geo.LatLng{Lat: lngLat[1], Lng: lngLat[0]})
	})

// date: std/time types take codecs too, Date("2026-11-09") ↔ a time.Time
// at midnight UTC.
var date = schema.NewCodec("std/time#Date",
	func(v haus.Value) (time.Time, error) {
		// The std/time rule already ran: this can't fail for a valid Date.
		text, _ := v.(haus.Variant).Arg(0).(haus.String)
		return time.Parse(time.DateOnly, text.String())
	},
	func(t time.Time) (haus.Value, error) {
		if y := t.Year(); y < 0 || y > 9999 {
			return nil, errors.New("the year is outside 0000–9999")
		}
		return haus.NewVariant(haus.MustTag("Date"), haus.Must(haus.NewString(t.Format(time.DateOnly))))
	})
