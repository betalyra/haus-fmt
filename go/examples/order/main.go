// The same order, decoded with the schema's own types and with the app's
// codecs. The same steps as rust/examples/order, on the same files.
// Run: go run ./examples/order (from go/).
package main

import (
	"fmt"
	"log"
	"math/big"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

// root is the folder of the repository.
func root() string {
	_, file, _, _ := runtime.Caller(0)
	return filepath.Join(filepath.Dir(file), "..", "..", "..")
}

// Order is the app's type for the schema's Root, with the codecs' types.
type Order struct {
	ID        *big.Int
	Customer  string
	Placed    time.Time
	Total     Amount
	DeliverTo [2]float64 // [lng, lat]
	Status    Status
}

// Status is one of Pending, Shipped and Cancelled.
type Status interface{ isStatus() }

type (
	Pending   struct{}
	Shipped   struct{ Tracking string }
	Cancelled struct{}
)

func (Pending) isStatus()   {}
func (Shipped) isStatus()   {}
func (Cancelled) isStatus() {}

// orders is the codec for the schema's Root, whose id it is given: an Order.
// It gets the value the schema decoded, after the types' rules and the
// other codecs have checked it (errors have the place of the value), and
// takes the fields' host values from their codecs.
func orders(id string) schema.Codec { return schema.NewCodec(id, decodeOrder, encodeOrder) }

func decodeOrder(r haus.Value) (Order, error) {
	get := func(k string) haus.Value { x, _ := r.(haus.Record).Get(k); return x }
	o := Order{Customer: get("customer").(haus.Variant).Arg(0).(haus.String).String()}
	o.ID, _ = get("id").(haus.Number).BigInt()
	placed, _ := date.Decode(get("placed"))
	total, _ := cents.Decode(get("total"))
	at, _ := geoJSON.Decode(get("deliverTo"))
	o.Placed, o.Total, o.DeliverTo = placed.(time.Time), total.(Amount), at.([2]float64)
	switch s := get("status").(haus.Variant); s.Tag().String() {
	case "Pending":
		o.Status = Pending{}
	case "Cancelled":
		o.Status = Cancelled{}
	default:
		payload, _ := s.Payload()
		tracking, _ := payload.Get("tracking")
		o.Status = Shipped{Tracking: tracking.(haus.String).String()}
	}
	return o, nil
}

// encodeOrder encodes an Order with the same codecs.
func encodeOrder(o Order) (haus.Value, error) {
	placed, err := date.Encode(o.Placed)
	if err != nil {
		return nil, err
	}
	total, err := cents.Encode(o.Total)
	if err != nil {
		return nil, err
	}
	at, err := geoJSON.Encode(o.DeliverTo)
	if err != nil {
		return nil, err
	}
	var status haus.Value
	switch s := o.Status.(type) {
	case Pending:
		status = haus.Must(haus.NewVariant(haus.MustTag("Pending")))
	case Cancelled:
		status = haus.Must(haus.NewVariant(haus.MustTag("Cancelled")))
	case Shipped:
		tracking, err := haus.NewString(s.Tracking)
		if err != nil {
			return nil, err
		}
		r := haus.Must(haus.NewRecord(haus.Field{Key: "tracking", Value: tracking}))
		status = haus.Must(haus.NewVariant(haus.MustTag("Shipped"), r))
	}
	id, err := haus.NumberFromBigInt(o.ID)
	if err != nil {
		return nil, err
	}
	customer, err := haus.NewString(o.Customer)
	if err != nil {
		return nil, err
	}
	return haus.NewRecord(
		haus.Field{Key: "id", Value: id},
		haus.Field{Key: "customer", Value: haus.Must(haus.NewVariant(haus.MustTag("UserId"), customer))},
		haus.Field{Key: "placed", Value: placed},
		haus.Field{Key: "total", Value: total},
		haus.Field{Key: "deliverTo", Value: at},
		haus.Field{Key: "status", Value: status},
	)
}

func parse(text string) haus.Value {
	v, err := haus.Parse([]byte(text))
	if err != nil {
		log.Fatal(err)
	}
	return v
}

func floats(xs [2]float64) string {
	return "[" + strconv.FormatFloat(xs[0], 'g', -1, 64) + ", " + strconv.FormatFloat(xs[1], 'g', -1, 64) + "]"
}

func main() {
	// The schema imports the official packages @haus-fmt/money and
	// @haus-fmt/geo, which are built in, with their rules: nothing gives them
	// to the compile. Reading the files is a step of its own; compiling reads
	// none.
	sources, err := schema.ReadSources(filepath.Join(root(), "examples", "order.schema.haus"))
	if err != nil {
		log.Fatal(err)
	}
	plainSchema, err := schema.Compile(sources)
	if err != nil {
		log.Fatal(err)
	}
	plainType, _ := plainSchema.Type("Root")
	typedSchema, err := schema.Compile(sources, schema.WithCodec(cents, geoJSON, date, orders(plainType.ID())))
	if err != nil {
		log.Fatal(err)
	}
	rootType, _ := typedSchema.Type("Root")
	text, err := os.ReadFile(filepath.Join(root(), "examples", "order.haus"))
	if err != nil {
		log.Fatal(err)
	}
	order := string(text)

	// Without codecs: Money is Money(Decimal, Currency), the Decimal as its exact text.
	decoded, err := plainType.Decode(parse(order))
	if err != nil {
		log.Fatal(err)
	}
	plain, _ := decoded.Value()
	get := func(k string) haus.Variant { x, _ := plain.(haus.Record).Get(k); return x.(haus.Variant) }
	total := get("total")
	fmt.Printf("plain:  %s pays %s %s\n", get("customer").Arg(0), total.Arg(0), total.Arg(1).(haus.Variant).Tag())

	// With codecs: an Order, whose fields have the codecs' types.
	typed, err := schema.Decode[Order](rootType, text)
	if err != nil {
		log.Fatal(err)
	}
	fmt.Printf("typed:  %s pays %s cents, deliver to [lng, lat] %s\n", typed.Customer, typed.Total.Cents, floats(typed.DeliverTo))
	fmt.Printf("placed: %s, a %s\n", typed.Placed.Format(time.DateOnly), typed.Placed.Weekday())

	// Variants are a sealed interface: switch on the type.
	switch s := typed.Status.(type) {
	case Shipped:
		fmt.Printf("status: shipped, tracking %s\n", s.Tracking)
	case Pending, Cancelled:
		fmt.Println("status: not on its way")
	}

	// Encoding with the same codecs gives back the same haus text.
	encoded, err := schema.EncodeFrom(rootType, typed)
	if err != nil {
		log.Fatal(err)
	}
	line := haus.Must(haus.FormatValue(encoded, haus.Compact.Options()))
	fmt.Println(strings.TrimSuffix(string(line), "\n"))

	// The packages' rules are always checked: Eur is a valid tag, but not
	// ISO-shaped, with codecs or without. Codecs can reject more values.
	eur := strings.Replace(order, "EUR", "Eur", 1)
	if _, err := plainType.Decode(parse(eur)); err != nil {
		fmt.Printf("Eur without codecs: %v\n", err)
	}
	if _, err := schema.Decode[Order](rootType, []byte(strings.Replace(order, "44.40", "44.405", 1))); err != nil {
		fmt.Printf("44.405 with codecs: %v\n", err)
	}
}
