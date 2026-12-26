package haus

import (
	"math/rand/v2"
	"strings"
	"testing"
	"unicode/utf8"
)

// texts returns many texts of up to 40 characters from alphabet.
func texts(alphabet []string, n int) []string {
	r := rand.New(rand.NewPCG(7, 11))
	out := make([]string, n)
	for k := range out {
		var b strings.Builder
		for range r.IntN(41) {
			b.WriteString(alphabet[r.IntN(len(alphabet))])
		}
		out[k] = b.String()
	}
	return out
}

// plainByte reports whether c is plain ASCII string text for skipPlainASCII.
func plainByte(c byte) bool { return c >= 0x20 && c < 0x7f && c != '"' && c != '\\' }

// skipPlainASCII skips exactly the whole blocks of eight plain ASCII bytes,
// and stringRun ends where plainRun with stringStop does.
func TestStringRun(t *testing.T) {
	alphabet := []string{"a", " ", "~", "!", "\"", "\\", "\n", "\t", "\r", "\x00", "\x1f", "\x7f", "é", "\u0080",
		"\u009f", "\u00a0", "\u2028", "\u2029", "\u202a", "\u2066", "€", "😀", "\xc2", "\xe2"}
	check := func(s string) {
		t.Helper()
		for start := 0; start <= len(s); start++ {
			want := start
			for want+8 <= len(s) && strings.IndexFunc(s[want:want+8], func(r rune) bool {
				return r >= 0x80 || !plainByte(byte(r))
			}) < 0 {
				want += 8
			}
			if got := skipPlainASCII(s, start); got != want {
				t.Fatalf("skipPlainASCII(%q, %d) = %d, want %d", s, start, got, want)
			}
			want = plainRun(s, start, &stringStop)
			ascii := strings.IndexFunc(s[start:want], func(r rune) bool { return r >= utf8.RuneSelf }) < 0
			if got, bits := stringRun(s, start); got != want || (bits < utf8.RuneSelf) != ascii {
				t.Fatalf("stringRun(%q, %d) = %d, %x, want %d", s, start, got, bits, want)
			}
		}
	}
	for _, s := range texts(alphabet, 20000) {
		check(s)
	}
	// Every byte, at every place of a block, after and before plain text.
	for c := range 256 {
		for at := range 8 {
			for _, n := range []int{8, 9, 16, 23} {
				b := []byte(strings.Repeat("a", n))
				b[at] = byte(c)
				check(string(b))
				check("abcdefgh" + string(b))
			}
		}
	}
}
