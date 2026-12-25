// The quickstart: data checked by its schema, decoding, encoding and
// errors. The same steps as rust/examples/quickstart, on the same files.
// Run: go run ./examples/quickstart (from go/).
package main

import (
	"fmt"
	"log"
	"math/big"
	"os"
	"path/filepath"
	"runtime"
	"strings"

	haus "github.com/betalyra/haus-fmt/go"
	"github.com/betalyra/haus-fmt/go/schema"
)

const reply = `Comment { author: "me", at: Instant("2026-11-16T09:00:00Z"), text: "+1", likes: 0, replies: [] }`

// examples is the folder of the shared example files.
func examples() string {
	_, file, _, _ := runtime.Caller(0)
	return filepath.Join(filepath.Dir(file), "..", "..", "..", "examples")
}

// comment is the record of a Comment { … }, which the schema checked.
func comment(v haus.Value) haus.Record {
	r, _ := v.(haus.Variant).Payload()
	return r
}

func field(v haus.Value, key string) haus.Value {
	x, _ := comment(v).Get(key)
	return x
}

func likes(v haus.Value) *big.Int {
	n, _ := field(v, "likes").(haus.Number).BigInt()
	for r := range field(v, "replies").(haus.Array).Values() {
		n.Add(n, likes(r))
	}
	return n
}

func depth(v haus.Value) int {
	deepest := 0
	for r := range field(v, "replies").(haus.Array).Values() {
		deepest = max(deepest, depth(r))
	}
	return 1 + deepest
}

// oneLine writes a value on one line, in the compact layout, which can write
// every value.
func oneLine(v haus.Value) string {
	return strings.TrimSuffix(string(haus.Must(haus.FormatValue(v, haus.Compact.Options()))), "\n")
}

// value is a decoded value that holds no secret.
func value(d schema.Decoded) haus.Value {
	v, ok := d.Value()
	if !ok {
		log.Fatal("a secret")
	}
	return v
}

func main() {
	// Read the schema file and what it imports, then compile it.
	sources, err := schema.ReadSources(filepath.Join(examples(), "thread.schema.haus"))
	if err != nil {
		log.Fatal(err)
	}
	s, err := schema.Compile(sources)
	if err != nil {
		log.Fatal(err)
	}
	root, _ := s.Type("Root")
	commentType, _ := s.Type("Comment")

	// 1. The thread, checked with its schema: Root is a Comment, whose replies are Comments.
	text, err := os.ReadFile(filepath.Join(examples(), "thread.haus"))
	if err != nil {
		log.Fatal(err)
	}
	thread, err := root.Parse(text)
	if err != nil {
		log.Fatal(err)
	}
	fmt.Printf("thread by %s: %d levels, %s likes\n", field(value(thread), "author"), depth(value(thread)), likes(value(thread)))

	// 2. Decode haus text with the schema, change it, encode it back. Values
	// don't change: a new one is built.
	decoded, err := commentType.Parse([]byte(reply))
	if err != nil {
		log.Fatal(err)
	}
	fields := comment(value(decoded)).Fields()
	for i, f := range fields {
		if f.Key == "likes" {
			n, _ := f.Value.(haus.Number).BigInt()
			fields[i].Value = haus.Must(haus.NumberFromBigInt(n.Add(n, big.NewInt(1))))
		}
	}
	liked := haus.Must(haus.NewVariant(haus.MustTag("Comment"), haus.Must(haus.NewRecord(fields...))))
	encoded, err := commentType.Encode(liked)
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println(oneLine(encoded))

	// 3. A value that doesn't match the schema is an error that says where.
	if _, err := commentType.Parse([]byte(strings.Replace(reply, "likes: 0", `likes: "lots"`, 1))); err != nil {
		fmt.Printf("error: %v\n", err)
	}
}
