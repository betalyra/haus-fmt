package haus

import (
	"fmt"
	"reflect"
	"strings"
	"testing"
)

// TestKeyIndex reads and builds records of sizes around those at which they
// get an index and at which it grows: each key is found, no other is, and a
// key given twice is an error at its place.
func TestKeyIndex(t *testing.T) {
	for _, n := range []int{0, 1, indexFrom - 1, indexFrom, indexFrom + 1, 32, 33, 64, 65, 1000, 5000} {
		var text strings.Builder
		fields := make([]Field, n)
		text.WriteString("{")
		for i := range fields {
			fields[i] = Field{Key: fmt.Sprintf("k%d", i), Value: NumberFromInt(int64(i))}
			fmt.Fprintf(&text, "%s:%d,", fields[i].Key, i)
		}
		v, err := Parse([]byte(text.String() + "}"))
		if err != nil {
			t.Fatal(n, err)
		}
		built := Must(NewRecord(fields...))
		if n > 0 && !reflect.DeepEqual(v, Value(built)) {
			t.Errorf("%d fields: the record read isn't the one built", n)
		}
		for _, r := range []Record{v.(Record), built, mkRecord(fields)} {
			for i, f := range fields {
				if x, ok := r.Get(f.Key); !ok || x != f.Value {
					t.Fatalf("%d fields: %s is %v, %v", n, f.Key, x, ok)
				}
				if _, ok := r.Get(fmt.Sprintf("other%d", i)); ok {
					t.Fatalf("%d fields: a key that isn't there was found", n)
				}
			}
		}
		if n == 0 {
			continue
		}
		again := fields[n/2]
		want := &Error{Code: CodeDuplicateKey, Line: 1, Column: text.Len() + 1}
		_, err = Parse([]byte(text.String() + again.Key + ":1}"))
		if e, ok := err.(*Error); !ok || e.Code != want.Code || e.Column != want.Column {
			t.Errorf("%d fields and one again: %v", n, err)
		}
		if _, err := NewRecord(append(fields, again)...); err == nil {
			t.Errorf("%d fields and one again were built", n)
		}
	}
}

// TestSharedValues reads texts one after the other with values that the
// parser shares and scratch stacks that it gives away: what was read before
// stays as it was.
func TestSharedValues(t *testing.T) {
	long := "[" + strings.Repeat("None,A,1,[],{},", maxPooledScratch) + "]"
	texts := []string{"[None,1,[],{}]", long, "[Some(2),B,A]", "{a:None,b:[A,A]}", long, "[C]"}
	var read []Value
	for _, text := range texts {
		v, err := Parse([]byte(text))
		if err != nil {
			t.Fatal(err)
		}
		read = append(read, v)
	}
	for i, text := range texts {
		if got := string(Canonical(read[i])); got != strings.Replace(text, ",]", "]", 1) {
			t.Errorf("text %d was read as %.80s", i, got)
		}
	}
}
