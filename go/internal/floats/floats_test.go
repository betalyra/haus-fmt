package floats

import (
	"flag"
	"math"
	"math/big"
	"math/rand/v2"
	"strconv"
	"strings"
	"testing"
)

// exact is the exact decimal value of x: every binary float has one.
func exact(x *big.Float) string {
	s := x.Text('f', 1200)
	return strings.TrimRight(strings.TrimRight(s, "0"), ".")
}

// TestLongHalfway: literals with hundreds of digits, exactly halfway between
// two floats or a hair above, round as their exact value says (found by the
// differential fuzzer: strconv.ParseFloat rounds such literals of more than
// 800 digits wrongly near the subnormals).
func TestLongHalfway(t *testing.T) {
	for _, bits := range []uint64{1, 2, 3, 0xfffffffffffff, 0x10000000000000, 0x10000000000001, 0x123456789abcd, 0x7fefffffffffffe} {
		lo, hi := math.Float64frombits(bits), math.Float64frombits(bits+1)
		mid := new(big.Float).SetPrec(2000).Add(big.NewFloat(lo), big.NewFloat(hi))
		mid.Quo(mid, big.NewFloat(2))
		half := exact(mid)
		even := lo
		if bits%2 == 1 {
			even = hi
		}
		cases := map[string]float64{
			half:                                  even,
			half + strings.Repeat("0", 100) + "1": hi,
			"-" + half + strings.Repeat("0", 100) + "1": -hi,
		}
		for lit, want := range cases {
			if got := Parse(lit, 64); got != want {
				t.Errorf("%d digits near %g: got %g, want %g", len(lit), lo, got, want)
			}
		}
	}
}

func TestZerosAndInfinities(t *testing.T) {
	long := strings.Repeat("1", 900)
	cases := []struct {
		lit  string
		bits int
		want float64
	}{
		{long + "e-7000", 64, 0},
		{"-" + long + "e-7000", 64, math.Copysign(0, -1)},
		{long + "e6000", 64, math.Inf(1)},
		{"-" + long + "e100", 32, math.Inf(-1)},
		{"0." + long, 32, float64(float32(0.11111111))},
	}
	for _, c := range cases {
		got := Parse(c.lit, c.bits)
		if got != c.want || math.Signbit(got) != math.Signbit(c.want) {
			t.Errorf("%.20s… as float%d: got %g, want %g", c.lit, c.bits, got, c.want)
		}
	}
}

// spelling is the one spelling of spec §15 built from strconv's shortest
// digits with strings, as the binding wrote it before Append: what Append
// must write.
func spelling(f float64, bits int) string {
	if f == 0 {
		if math.Signbit(f) {
			return "-0"
		}
		return "0"
	}
	e := strconv.FormatFloat(f, 'e', -1, bits)
	neg := strings.HasPrefix(e, "-")
	mant, exp, _ := strings.Cut(strings.TrimPrefix(e, "-"), "e")
	digits := strings.Replace(mant, ".", "", 1)
	x, _ := strconv.Atoi(exp)
	k, n := len(digits), x+1
	s := ""
	switch {
	case k <= n && n <= 21:
		s = digits + strings.Repeat("0", n-k)
	case 0 < n && n <= 21:
		s = digits[:n] + "." + digits[n:]
	case -6 < n && n <= 0:
		s = "0." + strings.Repeat("0", -n) + digits
	default:
		s = digits[:1]
		if k > 1 {
			s += "." + digits[1:]
		}
		s += "e" + strconv.Itoa(n-1)
	}
	if neg {
		s = "-" + s
	}
	return s
}

func TestAppend(t *testing.T) {
	floats := []float64{0, math.Copysign(0, -1), 1, -1, 0.1, 1.5e-7, 1e-7, 1e-6, 123e-9, 1e20, 1e21, 1.5e21, 123456789012345678901,
		math.MaxFloat64, math.SmallestNonzeroFloat64, -math.MaxFloat64, 5e-324, 2.2250738585072014e-308, 100, 1234.5678, 0.000001234}
	rng := rand.New(rand.NewPCG(1, 2))
	for range 200_000 {
		floats = append(floats, math.Float64frombits(rng.Uint64()))
		floats = append(floats, float64(rng.IntN(2_000_000)-1_000_000)/math.Pow10(rng.IntN(30)))
	}
	for _, f := range floats {
		if math.IsNaN(f) || math.IsInf(f, 0) {
			continue
		}
		for _, bits := range []int{64, 32} {
			x := f
			if bits == 32 {
				x = float64(float32(f))
				if math.IsInf(x, 0) {
					continue
				}
			}
			if got, want := string(Append(nil, x, bits)), spelling(x, bits); got != want {
				t.Fatalf("%v as float%d: Append writes %s, want %s", x, bits, got, want)
			}
		}
	}
}

var shortestN = flag.Int("shortest", 300_000, "how many random literals TestIsShortest checks")

// plain lays out the value 0.digits × 10^n as a plain decimal, as a
// normalized literal.
func plain(digits string, n int) string {
	switch {
	case n >= len(digits):
		return digits + strings.Repeat("0", n-len(digits))
	case n > 0:
		return digits[:n] + "." + digits[n:]
	default:
		return "0." + strings.Repeat("0", -n) + digits
	}
}

// TestIsShortest: wherever IsShortest says a literal is the spelling of its
// float, Append(Parse(lit)) gives it back. The literals are plain decimals of
// 1 to 18 digits at every magnitude around the limits, many of them the
// digits of a random float cut short, so near halfway between two floats,
// with zeros added at the end, and the exponent forms of the same.
func TestIsShortest(t *testing.T) {
	type want struct {
		lit  string
		bits int
		fast bool
	}
	// The fast path takes what it should, and leaves the rest.
	for _, c := range []want{
		{"0", 64, true}, {"-0", 64, true}, {"0", 32, true}, {"1", 64, true}, {"180", 64, true}, {"-16.0671326636", 64, true},
		{"0.5", 64, true}, {"0.000001", 64, true}, {"123456789012345", 64, true}, {"123456789012345000000", 64, true},
		{"0.1", 32, true}, {"3.14159", 32, true}, {"1.5", 32, true}, {"100000000000000000000", 32, true},
		{"0.0", 64, false}, {"-0.0", 64, false}, {"1.0", 64, false}, {"1.50", 64, false}, {"0.0000001", 64, false},
		{"1234567890123456", 64, false}, {"1234567.8901234567", 64, false}, {"1000000000000000000000", 64, false},
		{"1e5", 64, false}, {"1e-7", 64, false}, {"0e0", 64, false}, {"3.141593", 32, false}, {"16777217", 32, false},
		{"0.30000000000000004", 64, false}, {"01", 64, false}, {"00.5", 64, false}, {".5", 64, false}, {"1.", 64, false},
		{"", 64, false}, {"-", 64, false}, {"--1", 64, false}, {"1_000", 64, false}, {"+1", 64, false}, {"1.5x", 64, false},
	} {
		if got := IsShortest(c.lit, c.bits); got != c.fast {
			t.Errorf("IsShortest(%q, %d) = %v, want %v", c.lit, c.bits, got, c.fast)
		}
	}
	rng := rand.New(rand.NewPCG(3, 4))
	var lits []string
	add := func(digits string, n int) {
		lit := plain(digits, n)
		if rng.IntN(2) == 0 {
			lit = "-" + lit
		}
		lits = append(lits, lit, lit+"0", digits[:1]+"."+digits[1:]+"e"+strconv.Itoa(n-1))
		if !strings.Contains(lit, ".") {
			lits = append(lits, lit+".0")
		}
	}
	n := *shortestN
	if testing.Short() {
		n /= 10
	}
	for range n {
		// Random digits, the first not zero.
		k := 1 + rng.IntN(18)
		b := []byte{byte('1' + rng.IntN(9))}
		for range k - 1 {
			b = append(b, byte('0'+rng.IntN(10)))
		}
		add(strings.TrimRight(string(b), "0"), rng.IntN(32)-8)
		// The digits of a random float64 or float32, cut to 1 to 17 digits.
		f := math.Float64frombits(rng.Uint64() &^ (1 << 63))
		bits := 64
		if rng.IntN(2) == 0 {
			f, bits = float64(math.Float32frombits(rng.Uint32()&^(1<<31))), 32
		}
		if math.IsNaN(f) || math.IsInf(f, 0) || f == 0 {
			continue
		}
		e := strconv.FormatFloat(f, 'e', rng.IntN(17), bits)
		mant, exp, _ := strings.Cut(e, "e")
		x, _ := strconv.Atoi(exp)
		digits := strings.TrimRight(strings.Replace(mant, ".", "", 1), "0")
		// At its own magnitude when that is near the plain ones, else at one.
		if x < -8 || x > 23 {
			x = rng.IntN(32) - 9
		}
		add(digits, x+1)
	}
	for _, bits := range []int{64, 32} {
		fast := 0
		for _, lit := range lits {
			if !IsShortest(lit, bits) {
				continue
			}
			fast++
			if got := string(Append(nil, Parse(lit, bits), bits)); got != lit {
				t.Fatalf("float%d: IsShortest(%s), but Append(Parse) writes %s", bits, lit, got)
			}
		}
		t.Logf("float%d: %d of %d literals on the fast path", bits, fast, len(lits))
	}
}
