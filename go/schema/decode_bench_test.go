package schema_test

import (
	"strconv"
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// BenchmarkDecode decodes values with a schema without rules: haus text
// (parse and decode), and a value already parsed.
func BenchmarkDecode(b *testing.B) {
	s, err := schema.Parse([]byte(`type Item = { id: Int32, name: String, price: Decimal, tags: Array String, kind: Kind, note: Maybe String }
type Kind = closed < Book | Disc Int32 | Other String >
type Items = Array Item`))
	if err != nil {
		b.Fatal(err)
	}
	items, _ := s.Type("Items")
	var sb strings.Builder
	sb.WriteString("[")
	for i := range 10000 {
		if i > 0 {
			sb.WriteString(",\n")
		}
		kind := []string{"Book", "Disc(3)", `Other("x")`}[i%3]
		sb.WriteString(`{ id: ` + strconv.Itoa(i) + `, name: "item number ` + strconv.Itoa(i) +
			`", price: 19.9, tags: ["a", "bé"], kind: ` + kind + `, note: None }`)
	}
	sb.WriteString("]")
	data := []byte(sb.String())
	v, err := haus.Parse(data)
	if err != nil {
		b.Fatal(err)
	}
	b.Run("text", func(b *testing.B) {
		b.SetBytes(int64(len(data)))
		for b.Loop() {
			if _, err := items.Parse(data); err != nil {
				b.Fatal(err)
			}
		}
	})
	b.Run("value", func(b *testing.B) {
		b.SetBytes(int64(len(data)))
		for b.Loop() {
			if _, err := items.Decode(v); err != nil {
				b.Fatal(err)
			}
		}
	})
}
