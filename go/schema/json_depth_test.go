package schema_test

import (
	"strings"
	"testing"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// The depth limit is that of the haus value (spec §7.3, §16 "Limits"),
// whichever way a value holds another one, and however many brackets its JSON
// has. Reading JSON, decoding, encoding, checking and writing agree on it.

const jsonDepthSchema = `import std/time (Date)
import std/uuid (Uuid)

type Node = {
  int?: Int, date?: Date, uuid?: Uuid, any?: Any, record?: Node,
  maybe?: Maybe Node, twice?: Maybe (Maybe Node), array?: Array Node, map?: Map Node,
  maybeMap?: Maybe (Map Int), maybeAny?: Maybe Any, maybeArray?: Maybe (Array Int), box?: Maybe (Box Int),
  result?: Result Node Node, shape?: Shape, hidden?: Secret Node, maybeHidden?: Maybe (Secret Node),
}
type Box a = { value: a }
type Shape = < Fields { node: Node } | Named Node | One (Map Int) | Two Int Node | Unit | ...More >
type More = < Extra Int >
`

// jsonDepths are values of Node and their depths.
var jsonDepths = []struct {
	text  string
	depth int
}{
	{`{}`, 1},
	{`{ int: 1 }`, 1},
	{`{ record: {} }`, 2},
	{`{ date: Date("2026-01-01") }`, 2},
	{`{ uuid: Uuid("01890a5d-ac96-774b-bcce-b302099a8057") }`, 2},
	{`{ maybe: None }`, 1},
	{`{ maybe: Some {} }`, 2},
	{`{ maybe: Some { int: 1 } }`, 2},
	{`{ maybe: Some { maybe: Some { int: 1 } } }`, 3},
	{`{ twice: Some(None) }`, 2},
	{`{ twice: Some(Some { int: 1 }) }`, 3},
	{`{ array: [] }`, 2},
	{`{ array: [{}] }`, 3},
	{`{ map: {} }`, 2},
	{`{ map: { k: {} } }`, 3},
	{`{ maybeMap: Some { k: 1 } }`, 2},
	{`{ maybeArray: Some([]) }`, 3},
	{`{ box: Some { value: 1 } }`, 2},
	{`{ result: Ok { int: 1 } }`, 2},
	{`{ shape: Unit }`, 1},
	{`{ shape: Fields { node: {} } }`, 3},
	{`{ shape: Named {} }`, 2},
	{`{ shape: Named { int: 1 } }`, 2},
	{`{ shape: One { k: 1 } }`, 2},
	{`{ shape: Extra(1) }`, 2},
	{`{ shape: Two(1, {}) }`, 3},
	{`{ shape: New }`, 1},
	{`{ shape: New { x: 1 } }`, 2},
	{`{ shape: New([]) }`, 3},
	{`{ any: 1 }`, 1},
	{`{ any: T }`, 1},
	{`{ any: [] }`, 2},
	{`{ any: {} }`, 2},
	{`{ any: T { a: 1 } }`, 2},
	{`{ any: T([]) }`, 3},
	{`{ maybeAny: Some { a: 1 } }`, 2},
	{`{ maybeAny: Some([]) }`, 3},
	{`{ maybeAny: Some(T { a: 1 }) }`, 3},
	{`{ hidden: { int: 1 } }`, 2},
	{`{ maybeHidden: Some { int: 1 } }`, 2},
}

func TestDepthLimitIsOfTheValue(t *testing.T) {
	ty := mustType(t, mustSchema(t, jsonDepthSchema), "Node")
	s := mustSchema(t, jsonDepthSchema)
	for _, limit := range []int{1, 2, 3, 8, haus.DefaultMaxDepth} {
		three := schema.WithLimits(haus.Limits{MaxDepth: limit})
		larger := schema.WithLimits(haus.Limits{MaxDepth: limit + 1})
		for _, c := range jsonDepths {
			for depth := limit; depth <= limit+1; depth++ {
				around := depth - c.depth
				if around < 0 {
					continue
				}
				text := strings.Repeat("{ record: ", around) + c.text + strings.Repeat(" }", around)
				v, err := haus.ParseWith([]byte(text), haus.Limits{MaxDepth: limit + 1})
				if err != nil {
					t.Fatalf("%s: %v", c.text, err)
				}
				json, err := ty.ToJSON(v, larger, schema.RevealSecrets())
				if err != nil {
					t.Fatalf("%s: %v", c.text, err)
				}
				fromJSON := func(d schema.Decoded, err error) error {
					if err == nil && !haus.Equals(d.Reveal(), v) {
						t.Errorf("%s: read as %s", c.text, d.Reveal())
					}
					return err
				}
				for name, run := range map[string]func() error{
					"FromJSON": func() error { return fromJSON(ty.FromJSON(json, three)) },
					"FromJSONLines": func() error {
						all, err := ty.FromJSONLines(json, three)
						if err != nil {
							return err
						}
						return fromJSON(all[0], nil)
					},
					"Decode": func() error { _, err := ty.Decode(v, three); return err },
					"Encode": func() error { _, err := ty.Encode(v, three, schema.RevealSecrets()); return err },
					"ToJSON": func() error { _, err := ty.ToJSON(v, three, schema.RevealSecrets()); return err },
					"Format": func() error {
						_, err := ty.Format(v, haus.FormatOptions{}, three, schema.RevealSecrets())
						return err
					},
					"Check": func() error {
						opts := schema.CheckOptions{Limits: haus.Limits{MaxDepth: limit}}
						for _, i := range s.CheckValues("Node", []haus.Value{v}, opts).Issues {
							if i.Severity == schema.SeverityError {
								return i.Err()
							}
						}
						return nil
					},
				} {
					err := run()
					want := haus.CodeNestingTooDeep
					if strings.Contains(c.text, "idden") && c.depth == 2 && !strings.Contains(c.text, "Some") {
						want = haus.CodeInvalidSecret // the level too many is inside the secret
					}
					switch {
					case depth == limit && err != nil:
						t.Errorf("%s %s at the limit %d: %v", name, c.text, limit, err)
					case depth > limit && !hasCode(err, want):
						t.Errorf("%s %s over the limit %d: %v, not %s", name, c.text, limit, err, want)
					}
				}
			}
		}
	}
}

// What a secret holds may have no JSON form: then the error is at the secret
// and says nothing of it (spec §15, §16.3).
func TestSecretWithoutJSONForm(t *testing.T) {
	ty := mustType(t, mustSchema(t, `type R = { s: Secret (Array Odd), o?: Odd }
type Odd = < Odd { _tag: Int } | Even >
`), "R")
	v, err := haus.Parse([]byte(`{ s: [Even, Odd { _tag: 42 }] }`))
	if err != nil {
		t.Fatal(err)
	}
	for name, write := range map[string]func() error{
		"ToJSON": func() error { _, err := ty.ToJSON(v, schema.RevealSecrets()); return err },
		"JSONTo": func() error { return ty.JSONTo(&strings.Builder{}, v, schema.RevealSecrets()) },
	} {
		err := write()
		e, ok := err.(*haus.Error)
		if !ok || e.Code != haus.CodeInvalidSecret || e.Path != "$.s" || strings.Contains(e.Message, "_tag") {
			t.Errorf("%s: %v", name, err)
		}
	}
	v, _ = haus.Parse([]byte(`{ s: [], o: Odd { _tag: 42 } }`))
	if _, err := ty.ToJSON(v); !hasCode(err, haus.CodeCannotEncode) {
		t.Errorf("a secret not revealed: %v", err)
	}
	if _, err := ty.ToJSON(v, schema.RevealSecrets()); !hasCode(err, haus.CodeNoJSONForm) {
		t.Errorf("outside the secret: %v", err)
	}
}

func hasCode(err error, code haus.ErrorCode) bool {
	e, ok := err.(*haus.Error)
	return ok && e.Code == code
}
