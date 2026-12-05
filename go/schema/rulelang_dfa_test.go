package schema

import (
	"math/rand/v2"
	"os"
	"slices"
	"testing"
)

// The DFA (rulelang_dfa.go) against the simulation of the automaton: the
// same verdict and the same captures, on every text over a small alphabet
// and on mutations of std/time's examples.

const dfaRules = `
pattern tail = {a: "x"*} "x" {b: "y"?}
type Tail = closed < Tail String >
  by "a test"
  where Tail(s): s is tail "z"?
  ok  Tail("xxy")
  bad Tail("y")

type Loop = closed < Loop String >
  by "a test"
  where Loop(s): s is ("x" | "é" "y"*)* {r: "z"*1..2} {q: "y"?}
  ok  Loop("xyyéz")
  bad Loop("y")

type Plain = closed < Plain String >
  by "a test"
  where Plain(s): s is ("x" | "y")* "é"
  ok  Plain("xyé")
  bad Plain("x")
`

// automataOf returns the automata of the is conditions of the rules of the
// schema's types.
func automataOf(t *testing.T, src []byte) []*automaton {
	t.Helper()
	s, err := Parse(src)
	if err != nil {
		t.Fatal(err)
	}
	var out []*automaton
	for _, def := range s.definitions {
		r := def.template.lang
		if r == nil {
			continue
		}
		for _, cr := range r.cases {
			for _, cd := range cr.conds {
				if cd.is != nil {
					out = append(out, cd.is.auto)
				}
			}
		}
	}
	return out
}

func sameMatch(t *testing.T, a *automaton, text string) {
	t.Helper()
	got, gotOK := a.run(text, nil)
	want, wantOK := a.simulate(text, nil)
	if gotOK != wantOK || gotOK && !slices.Equal(readCaps(a, got), readCaps(a, want)) {
		t.Fatalf("%q: the DFA gives %v %v, the simulation %v %v", text, gotOK, got, wantOK, want)
	}
}

// readCaps are the offsets of caps that a check reads: both of a capture,
// where a use of a named pattern closes.
func readCaps(a *automaton, caps []int32) []int32 {
	var out []int32
	for t, tg := range a.tags {
		if tg.capture {
			out = append(out, caps[2*t])
		}
		out = append(out, caps[2*t+1])
	}
	return out
}

func TestDFAAsSimulation(t *testing.T) {
	autos := automataOf(t, []byte(dfaRules))
	alphabet := []string{"x", "y", "z", "é"}
	texts := []string{""}
	for range 7 {
		var longer []string
		for _, s := range texts {
			for _, c := range alphabet {
				longer = append(longer, s+c)
			}
		}
		texts = append(texts, longer...)
	}
	for _, a := range autos {
		for _, s := range slices.Compact(texts) {
			sameMatch(t, a, s)
		}
	}
	if !slices.ContainsFunc(autos, func(a *automaton) bool { return a.dfa.ok && !a.dfa.single }) {
		t.Fatal("no automaton has a state of several positions")
	}
}

func TestDFAStdTime(t *testing.T) {
	src, err := os.ReadFile("../../spec/std/time.schema.haus")
	if err != nil {
		t.Fatal(err)
	}
	examples := []string{"2026-11-09", "14:30:00.250", "2026-11-09T14:30:00.5-23:59",
		"2027-03-29T10:00:00+01:00[Europe/Lisbon]", "P1Y2M3W4DT5H6M7.5S", "PT0.000S", "2026-11", "Etc/GMT+1"}
	pieces := []byte("0129-:.TZPYMWDHS+[]/aé")
	rng := rand.New(rand.NewPCG(1, 2))
	for _, a := range automataOf(t, src) {
		for _, ex := range examples {
			sameMatch(t, a, ex)
			for range 300 {
				b := []byte(ex)
				switch i := rng.IntN(len(b)); rng.IntN(3) {
				case 0:
					b[i] = pieces[rng.IntN(len(pieces))]
				case 1:
					b = slices.Delete(b, i, i+1)
				default:
					b = slices.Insert(b, i, pieces[rng.IntN(len(pieces))])
				}
				sameMatch(t, a, string(b))
			}
		}
	}
}
