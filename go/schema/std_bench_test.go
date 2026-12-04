package schema_test

import (
	"testing"

	"github.com/betalyra/haus-fmt/go/schema"
)

// BenchmarkStdTime checks a valid and an invalid string of each std/time
// type with its rule, on the rule engine (CheckTime): the baseline of the
// engine's speed on the standard module's rules.
func BenchmarkStdTime(b *testing.B) {
	inputs := map[string][2]string{
		"Date":          {"2026-11-09", "2026-02-29"},
		"Time":          {"14:30:00.250", "24:00:00"},
		"DateTime":      {"2026-11-09T14:30:00", "2026-11-09t14:30:00"},
		"Instant":       {"2026-11-09T14:30:00.5-23:59", "2026-11-09T14:30:00-00:00"},
		"ZonedDateTime": {"2027-03-29T10:00:00+01:00[Europe/Lisbon]", "2027-03-29T10:00:00+01:00[Europe/../etc]"},
		"Duration":      {"P1Y2M3W4DT5H6M7.5S", "P1DT0S"},
		"YearMonth":     {"2026-11", "2026-13"},
		"TimeZone":      {"America/Argentina/Buenos_Aires", "Europe//Lisbon"},
	}
	for _, name := range schema.TimeTypes {
		for i, kind := range []string{"valid", "invalid"} {
			text := inputs[name][i]
			if err := schema.CheckTime(name, text); (err != nil) != (i == 1) {
				b.Fatalf("%s %q: %v", name, text, err)
			}
			b.Run(name+"/"+kind, func(b *testing.B) {
				for b.Loop() {
					_ = schema.CheckTime(name, text)
				}
			})
		}
	}
}
