package haus

import (
	"errors"
	"io"
	"math"
	"math/big"
	"strings"
	"testing"
)

func codeOf(err error) ErrorCode {
	var e *Error
	if errors.As(err, &e) {
		return e.Code
	}
	return ""
}

// Values built in code for the tests.
func str(s string) String                   { return Must(NewString(s)) }
func arr(items ...Value) Array              { return Must(NewArray(items...)) }
func vrt(tag string, args ...Value) Variant { return Must(NewVariant(MustTag(tag), args...)) }

func TestPositions(t *testing.T) {
	cases := []struct {
		src       string
		line, col int
	}{
		{"[1 2]", 1, 4},
		{"\uFEFF[1 2]", 1, 5},                  // a byte order mark is a character (spec §8)
		{"[\"😀\" 2]", 1, 6},                    // an emoji is one column
		{"[\r\n  1 2]", 2, 5},                  // CR LF is one line break
		{"[\"a\u2028\" 2]", 1, 4},              // a raw U+2028 is control-character
		{"[\"\\u{2028}\" 2]", 1, 13},           // escaped, it is a character like any other
		{"{\n  a: 1,\n  b: x }", 3, 6},         // bare-identifier
		{"// c\n\"a\x01b\"", 2, 3},             // control-character
		{"\"\"\"\n  ok\n bad\n  \"\"\"", 3, 1}, // block-string-indent
		{"\"\"\"", 1, 4},                       // block-string-opening at the end of the input
		{"[1,\r\n\"\"\"  ", 2, 6},
		{"[ -1e6145 ]", 1, 3}, // every number error at the literal's first character
		{"[ 1_ ]", 1, 3},
	}
	for _, c := range cases {
		_, err := ParseAll([]byte(c.src))
		var e *Error
		if !errors.As(err, &e) {
			t.Errorf("%q: no error", c.src)
			continue
		}
		if e.Line != c.line || e.Column != c.col {
			t.Errorf("%q: %d:%d, want %d:%d (%v)", c.src, e.Line, e.Column, c.line, c.col, e)
		}
	}
	if _, err := ParseAll([]byte("[1, \xff]")); codeOf(err) != CodeInvalidUTF8 {
		t.Errorf("invalid UTF-8: %v", err)
	} else if e := err.(*Error); e.Column != 5 {
		t.Errorf("invalid UTF-8 at column %d", e.Column)
	}
}

func TestVersionDirective(t *testing.T) {
	for src, want := range map[string]ErrorCode{
		"#haus 2\n{ a: 1 }":       CodeVersionDirective,
		"\uFEFF#haus 2\n{ a: 1 }": CodeVersionDirective,
		"#hello":                  CodeExpectedValue,
		" #haus 2":                CodeExpectedValue,
	} {
		if _, err := ParseAll([]byte(src)); codeOf(err) != want {
			t.Errorf("%q: %v, want %s", src, err, want)
		}
	}
}

func TestLimits(t *testing.T) {
	deep := func(n int, open, closer string) string {
		return strings.Repeat(open, n) + "1" + strings.Repeat(closer, n)
	}
	cases := []struct {
		src  string
		lim  Limits
		code ErrorCode
	}{
		{deep(256, "[", "]"), Limits{}, ""},
		{deep(257, "[", "]"), Limits{}, CodeNestingTooDeep},
		{deep(3, "A(", ")"), Limits{MaxDepth: 3}, ""},
		{deep(4, "A(", ")"), Limits{MaxDepth: 3}, CodeNestingTooDeep},
		{"Some { a: 1 }", Limits{MaxDepth: 1}, ""},
		{"Some({ a: 1 })", Limits{MaxDepth: 1}, CodeNestingTooDeep},
		{`"ééé"`, Limits{MaxTextLength: 5}, ""},
		{`"éééé"`, Limits{MaxTextLength: 5}, CodeTextTooLong},
		{"\uFEFF12345", Limits{MaxTextLength: 5}, ""},
		{"1,2,3,", Limits{MaxTextLength: 5}, CodeTextTooLong},
		{"[1,,2,3,4]", Limits{MaxTextLength: 5}, CodeTextTooLong}, // before parsing
		{"12345\xff", Limits{MaxTextLength: 5}, CodeInvalidUTF8},
		{"123456\xff", Limits{MaxTextLength: 5}, CodeTextTooLong},
		{"12345", Limits{MaxNumberLength: 5}, ""},
		{"-12345", Limits{MaxNumberLength: 5}, CodeNumberTooLong},
		{"1_000", Limits{MaxNumberLength: 5}, ""},
		{"0xFFFF", Limits{MaxNumberLength: 6}, ""},                 // 4 hex digits: 65535 fits 5 characters
		{"0xFFFFF", Limits{MaxNumberLength: 7}, CodeNumberTooLong}, // 5 hex digits may not fit 6
		{"1e10", Limits{MaxExponent: 10}, ""},
		{"1e-11", Limits{MaxExponent: 10}, CodeExponentTooLarge},
		{"1e0000000000000000000010", Limits{MaxExponent: 10}, ""},
		{"1e1000000000", Limits{MaxExponent: math.MaxInt}, ""},
		{"1e1000000000", Limits{MaxExponent: 999999999}, CodeExponentTooLarge},
		{"1e10000000000000000000000000", Limits{MaxExponent: math.MaxInt}, CodeExponentTooLarge},
		// Parsing measures the text, not its values.
		{"[-0x10]", Limits{MaxTextLength: 7}, ""},
	}
	for _, c := range cases {
		_, err := ParseAllWith([]byte(c.src), c.lim)
		if codeOf(err) != c.code {
			t.Errorf("%.40q %+v: %v, want %q", c.src, c.lim, err, c.code)
		}
	}
	for _, depth := range []int{MaxSupportedDepth + 1, -1} {
		if _, err := ParseAllWith([]byte("1"), Limits{MaxDepth: depth}); codeOf(err) != CodeUnsupportedDepth {
			t.Errorf("unsupported depth %d: %v", depth, err)
		}
	}
	if _, err := ParseAllWith([]byte(deep(MaxSupportedDepth, "[", "]")), Limits{MaxDepth: MaxSupportedDepth}); err != nil {
		t.Errorf("the supported depth: %v", err)
	}
	if got := DefaultLimits().MaxHexDigits(); got != 829 {
		t.Errorf("MaxHexDigits: %d", got)
	}
	for n, h := range map[int]int{1: 0, 2: 0, 3: 1, 5: 3, 6: 4, 7: 4, 1000: 829} {
		if got := (Limits{MaxNumberLength: n}).MaxHexDigits(); got != h {
			t.Errorf("MaxHexDigits(%d) = %d, want %d", n, got, h)
		}
	}
}

func TestParseOne(t *testing.T) {
	for _, src := range []string{"", "// nothing", "1, 2", "1, 2,"} {
		if _, err := Parse([]byte(src)); codeOf(err) != CodeNotOneValue {
			t.Errorf("%q: %v", src, err)
		}
	}
	if v, err := Parse([]byte("1,")); err != nil || v.(Number).String() != "1" {
		t.Errorf("1,: %v %v", v, err)
	}
}

func TestNumbers(t *testing.T) {
	for lit, want := range map[string]string{
		"1_000": "1000", "0xFF": "255", "-0x0": "-0", "0b1010": "10", "1E+05": "1e5",
		"1e-07": "1e-7", "1e-0": "1e0", "19.90": "19.90", "-0": "-0", "1.5e00_1": "1.5e1",
		"1E-0000000000000000000007": "1e-7",
	} {
		n, err := ParseNumber(lit)
		if err != nil || n.String() != want {
			t.Errorf("%s: %v %v, want %s", lit, n, err, want)
		}
	}
	for _, bad := range []string{"", "1 ", "+1", "007", "1.", "0X1", "1e", "1__0", "-", "NaN", "01"} {
		if _, err := ParseNumber(bad); codeOf(err) != CodeInvalidNumber {
			t.Errorf("%q: %v", bad, err)
		}
	}
	if n := NumberFromInt(-42); n.String() != "-42" || !n.IsInteger() {
		t.Error(n)
	}
	big1, _ := new(big.Int).SetString("123456789012345678901234567890", 10)
	if n, err := NumberFromBigInt(big1); err != nil || n.String() != big1.String() {
		t.Error(n, err)
	}
	if (Number{}).String() != "0" {
		t.Error("zero Number")
	}
	if b, ok := mustNumber(t, "1e2").BigInt(); ok || b != nil {
		t.Error("1e2 is an integer")
	}
	if b, ok := mustNumber(t, "0xFF").BigInt(); !ok || b.Int64() != 255 {
		t.Error("0xFF")
	}
}

func mustNumber(t *testing.T, s string) Number {
	n, err := ParseNumber(s)
	if err != nil {
		t.Fatal(err)
	}
	return n
}

// shared returns a value built in code whose arrays share one another: n
// levels of [x, x], whose size is 2^(n+1)−1.
func shared(n int) (Value, error) {
	var v Value = NumberFromInt(1)
	for range n {
		a, err := NewArray(v, v)
		if err != nil {
			return nil, err
		}
		v = a
	}
	return v, nil
}

// TestConstructors: values built in code are checked when they are built,
// with the code of the mistake and the default limits of spec §7, each one
// past them refused where it is built (test-suite/README.md, "Values built
// in code").
func TestConstructors(t *testing.T) {
	one := NumberFromInt(1)
	const most = DefaultMaxTextLength - 2 // and the comma and the line break after a value
	deepest := Value(one)
	for range DefaultMaxDepth {
		deepest = arr(deepest)
	}
	cases := map[string]struct {
		build func() error
		code  ErrorCode
	}{
		"a lowercase tag":        {func() error { _, err := NewTag("lower"); return err }, CodeInvalidTag},
		"a tag that isn't UTF-8": {func() error { _, err := NewTag("A\xff"); return err }, CodeInvalidTag},
		"a tag too long":         {func() error { _, err := NewTag("T" + strings.Repeat("a", most)); return err }, CodeTextTooLong},
		"01":                     {func() error { _, err := ParseNumber("01"); return err }, CodeInvalidNumber},
		"NaN":                    {func() error { _, err := ParseNumber("NaN"); return err }, CodeInvalidNumber},
		"a key twice": {func() error {
			_, err := NewRecord(Field{"a", str("x")}, Field{"a", str("y")})
			return err
		}, CodeDuplicateKey},
		// An unpaired surrogate (U+D800 as WTF-8) has no UTF-8 form.
		"a surrogate": {func() error { _, err := NewString("a\xed\xa0\x80"); return err }, CodeCannotEncode},
		"a key that isn't UTF-8": {func() error {
			_, err := NewRecord(Field{"\xff", one})
			return err
		}, CodeCannotEncode},
		"a nil item":       {func() error { _, err := NewArray(one, nil); return err }, CodeCannotEncode},
		"a nil field":      {func() error { _, err := NewRecord(Field{"a", nil}); return err }, CodeCannotEncode},
		"the zero Variant": {func() error { _, err := NewVariant(MustTag("A"), Variant{}); return err }, CodeCannotEncode},
		"the zero Tag":     {func() error { _, err := NewVariant(Tag{}); return err }, CodeCannotEncode},
		"a string too long": {func() error {
			_, err := NewString(strings.Repeat("é", most-1))
			return err
		}, CodeTextTooLong},
		"bytes too long": {func() error { _, err := NewBytes(make([]byte, most/2)); return err }, CodeTextTooLong},
		"a key too long": {func() error { _, err := NewRecord(Field{strings.Repeat("k", most-3), one}); return err }, CodeTextTooLong},
		"1001 digits":    {func() error { _, err := ParseNumber("1" + strings.Repeat("0", 1000)); return err }, CodeNumberTooLong},
		"840 hex digits": {func() error { _, err := ParseNumber("0x" + strings.Repeat("f", 840)); return err }, CodeNumberTooLong},
		"a big int": {func() error {
			_, err := NumberFromBigInt(new(big.Int).Exp(big.NewInt(10), big.NewInt(1000), nil))
			return err
		}, CodeNumberTooLong},
		"1e6145":     {func() error { _, err := ParseNumber("1e6145"); return err }, CodeExponentTooLarge},
		"257 levels": {func() error { _, err := NewArray(deepest); return err }, CodeNestingTooDeep},
		"257 levels in a record": {func() error {
			_, err := NewRecord(Field{"a", deepest})
			return err
		}, CodeNestingTooDeep},
		"257 levels of a record payload": {func() error {
			_, err := NewVariant(MustTag("T"), Must(NewRecord(Field{"a", deepest.(Array).At(0)})), NumberFromInt(1))
			return err
		}, CodeNestingTooDeep},
		// x(n+1) = [xn, xn]: the first array over the limit is refused where it is built.
		"shared parts": {func() error { _, err := shared(23); return err }, CodeTextTooLong},
	}
	for name, c := range cases {
		if err := c.build(); codeOf(err) != c.code {
			t.Errorf("%s: %v, want %s", name, err, c.code)
		}
	}
	// One within each limit is built, and written and read back with the
	// default limits.
	fine := []Value{
		deepest,
		Must(ParseNumber("1" + strings.Repeat("0", 999))),
		Must(ParseNumber("-1e6144")),
		Must(ParseNumber(strings.Repeat("1_", 600) + "1")), // more than 1000 characters, 601 digits
		Must(NewVariant(MustTag("T"), Must(NewRecord(Field{"a", Must(shared(12))})))),
	}
	// The longest string, and one character more.
	if _, err := NewString(strings.Repeat("é", most-2)); err != nil {
		t.Errorf("the longest string: %v", err)
	}
	for i, v := range fine {
		for _, l := range []Layout{Pretty, Compact, Minimised} {
			back, err := Parse(Must(FormatValue(v, l.Options())))
			if err != nil || !Equals(back, v) {
				t.Errorf("%d %s: %v", i, l, err)
			}
		}
		if err := CheckValue(v, Limits{}); err != nil {
			t.Errorf("%d: %v", i, err)
		}
	}
}

// TestBuiltFromParsed: a container built from parsed parts counts their
// length and depth, which parsing recorded (spec §7.2, limits.built.parsed).
func TestBuiltFromParsed(t *testing.T) {
	deep := strings.Repeat("[", 300) + strings.Repeat("]", 300)
	v, err := ParseWith([]byte(deep), Limits{MaxDepth: 300})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := NewArray(v); codeOf(err) != CodeNestingTooDeep {
		t.Errorf("built on a deep parsed part: %v", err)
	}
	small, _ := Parse([]byte("[[1, 2], [3, 4]]"))
	if lengthOf(small) != 13 || depthOf(small) != 2 {
		t.Errorf("length %d, depth %d", lengthOf(small), depthOf(small))
	}
	if err := CheckValue(small, Limits{MaxTextLength: 14}); codeOf(err) != CodeTextTooLong {
		t.Errorf("CheckValue: %v", err)
	}
	if a := arr(small, small); lengthOf(a) != 29 || depthOf(a) != 3 {
		t.Errorf("length %d, depth %d", lengthOf(a), depthOf(a))
	}
	payload, _ := Parse([]byte("T { a: 1 }"))
	if lengthOf(payload) != 6 || depthOf(payload) != 1 {
		t.Errorf("T { a: 1 }: length %d, depth %d", lengthOf(payload), depthOf(payload))
	}
}

// TestImmutable: a value can't be changed after it is built (spec §11):
// constructors copy what they are given, and accessors give copies.
func TestImmutable(t *testing.T) {
	items := []Value{str("a"), str("b")}
	a := arr(items...)
	items[0] = str("changed")
	a.Items()[1] = str("changed")
	fields := []Field{{"x", NumberFromInt(1)}}
	r := Must(NewRecord(fields...))
	fields[0].Value = str("changed")
	r.Fields()[0].Value = str("changed")
	args := []Value{NumberFromInt(1)}
	v := vrt("Some", args...)
	args[0] = str("changed")
	v.Args()[0] = str("changed")
	raw := []byte{1, 2}
	b := Must(NewBytes(raw))
	raw[0] = 9
	b.Bytes()[1] = 9
	want := `[["a","b"],{x:1},Some(1),x"0102"]`
	if got := Canonical(arr(a, r, v, b)); got != want {
		t.Errorf("got %s, want %s", got, want)
	}
}

func TestRecords(t *testing.T) {
	var fields []Field
	for i := range 40 {
		fields = append(fields, Field{string(rune('a'+i%26)) + strings.Repeat("x", i/26), NumberFromInt(int64(i))})
	}
	r, err := NewRecord(fields...)
	if err != nil {
		t.Fatal(err)
	}
	if v, ok := r.Get("nx"); !ok || v.(Number).String() != "39" {
		t.Errorf("Get: %v %v", v, ok)
	}
	if _, ok := r.Get("zz"); ok {
		t.Error("Get of a missing key")
	}
	if r.At(39).Key != "nx" || r.Len() != 40 {
		t.Error("At")
	}
	// A large record with a duplicate is found by the parser too.
	src := "{"
	for _, f := range fields {
		src += f.Key + ": 1, "
	}
	if _, err := ParseAll([]byte(src + "}")); err != nil {
		t.Fatal(err)
	}
	if _, err := ParseAll([]byte(src + "kx: 2 }")); codeOf(err) != CodeDuplicateKey {
		t.Errorf("large duplicate: %v", err)
	}
	var empty Record
	if empty.Len() != 0 || Canonical(empty) != "{}" || !Equals(empty, Must(NewRecord())) {
		t.Error("zero Record")
	}
	if !Equals(Array{}, arr()) || Canonical(Array{}) != "[]" || Canonical(String{}) != `""` || Canonical(Bytes{}) != `x""` {
		t.Error("zero values")
	}
}

func TestCanonical(t *testing.T) {
	cases := map[string]string{
		`Order { total: 19.90, id: 0xFF, "x-y": 1e+5, p: Point(1, 2) }`: `Order{id:255,p:Point(1,2),total:19.90,"x-y":1e5}`,
		`Tag({ b: 1, a: 2 })`:                        `Tag{a:2,b:1}`,
		`["\u{41}", x"0B 34", "a\tb\u{1b}\u{202E}"]`: `["A",x"0b34","a\tb\u{1B}\u{202E}"]`,
		// Keys sort by code point, not UTF-16 unit: U+FF61 before U+1F600.
		`{ "😀": 1, "｡": 2, "Z": 3, a: 4 }`: `{"Z":3,a:4,"｡":2,"😀":1}`,
	}
	for src, want := range cases {
		v, err := Parse([]byte(src))
		if err != nil {
			t.Fatal(err)
		}
		if got := Canonical(v); got != want {
			t.Errorf("%s: %s, want %s", src, got, want)
		}
	}
	vs, _ := ParseAll([]byte(`1, "a", Order { id: 0xFF },`))
	one, _ := ParseAll([]byte(`1,"a",Order{id:255}`))
	if HashAll(vs) != HashAll(one) {
		t.Error("hashAll")
	}
	if h := HashAll(nil); h != "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" {
		t.Errorf("empty hash %s", h)
	}
	v, _ := Parse([]byte("{ a: 1 }"))
	if Hash(v) != HashAll([]Value{v}) {
		t.Error("hash(v) != hashAll([v])")
	}
	// A value whose parts share one another, within the text limit: its
	// canonical form writes each part as often as it occurs.
	dag := Must(shared(3))
	if got := Canonical(dag); got != "[[[1,1],[1,1]],[[1,1],[1,1]]]" {
		t.Errorf("dag: %s", got)
	}
}

// TestNotAValue: a nil Value and the zero Variant are no values: the total
// functions panic on them, as on a nil map (a programming error).
func TestNotAValue(t *testing.T) {
	for name, f := range map[string]func(){
		"Canonical nil":       func() { Canonical(nil) },
		"Hash zero Variant":   func() { Hash(Variant{}) },
		"FormatValue nil":     func() { Must(FormatValue(nil, DefaultFormatOptions())) },
		"Equals zero Variant": func() { Equals(Variant{}, Variant{}) },
		"ToHausJSON nil":      func() { ToHausJSON(nil) },
	} {
		func() {
			defer func() {
				if recover() == nil {
					t.Errorf("%s doesn't panic", name)
				}
			}()
			f()
		}()
	}
}

func TestTags(t *testing.T) {
	for _, name := range []string{"A", "None", "EUR", "T_1", "X" + strings.Repeat("y", 100)} {
		if tag, err := NewTag(name); err != nil || tag.String() != name || tag.IsZero() {
			t.Errorf("%s: %v %v", name, tag, err)
		}
	}
	for _, name := range []string{"", "lower", "_A", "1A", "A-B", "Ä", "A b"} {
		if _, err := NewTag(name); codeOf(err) != CodeInvalidTag {
			t.Errorf("%q: %v", name, err)
		}
	}
	if some, _ := NewTag("Some"); some != MustTag("Some") || some == MustTag("None") || !(Tag{}).IsZero() {
		t.Error("tags compare by name")
	}
	defer func() {
		if recover() == nil {
			t.Error("MustTag of an invalid name doesn't panic")
		}
	}()
	MustTag("bad")
}

// TestAnyDepth: canonical, hash, hashAll, equals and compare work for a
// value of any depth, bounded only by memory (spec §12): here, values
// parsed at the deepest depth this binding supports.
func TestAnyDepth(t *testing.T) {
	nested := func(inner string) Value {
		var b strings.Builder
		for i := range MaxSupportedDepth / 2 {
			if i%2 == 0 {
				b.WriteString("[")
			} else {
				b.WriteString(`Node { "a b": "x", next: `)
			}
		}
		b.WriteString(inner)
		for i := MaxSupportedDepth/2 - 1; i >= 0; i-- {
			if i%2 == 0 {
				b.WriteString("]")
			} else {
				b.WriteString("}")
			}
		}
		v, err := ParseWith([]byte(b.String()), Limits{MaxDepth: MaxSupportedDepth})
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
	a, b, c := nested("1"), nested("1"), nested("2")
	ca := Canonical(a)
	if Canonical(b) != ca {
		t.Error("Canonical of a copy")
	}
	if !strings.HasPrefix(ca, `[Node{"a b":"x",next:[Node{"a b":"x",next:`) {
		t.Errorf("Canonical: %.40s", ca)
	}
	if Hash(a) != Hash(b) || Hash(a) == Hash(c) {
		t.Error("Hash")
	}
	if HashAll([]Value{a, c}) == HashAll([]Value{a, b}) {
		t.Error("HashAll")
	}
	if !Equals(a, b) || Equals(a, c) {
		t.Error("Equals")
	}
	if Compare(a, b) != 0 || Compare(a, c) != -1 || Compare(c, a) != 1 {
		t.Error("Compare")
	}
	deepest := func(l Layout) FormatOptions { // pretty indents 10,000 levels
		return l.Options().WithLimits(Limits{MaxDepth: MaxSupportedDepth, MaxTextLength: 1 << 30})
	}
	for _, l := range []Layout{Pretty, Compact, Minimised} {
		if back, err := ParseWith(Must(FormatValue(a, deepest(l))), deepest(l).Limits()); err != nil || !Equals(back, a) {
			t.Errorf("%s: %v", l, err)
		}
	}
}

func TestCheckValue(t *testing.T) {
	huge := mustNumber(t, "1e100")
	rec := Must(NewRecord(Field{Key: "a-b", Value: arr(str("ok"))}))
	cases := []struct {
		v    Value
		lim  Limits
		code ErrorCode
		path string
	}{
		{str("ok"), Limits{}, "", ""},
		{huge, Limits{MaxExponent: 99}, CodeExponentTooLarge, "$"},
		{mustNumber(t, "123"), Limits{MaxNumberLength: 2}, CodeNumberTooLong, "$"},
		{str("abc"), Limits{MaxTextLength: 6}, CodeTextTooLong, "$"},
		{str("éé"), Limits{MaxTextLength: 6}, "", ""},
		{rec, Limits{}, "", ""},
		{vrt("T", arr(arr())), Limits{MaxDepth: 1}, CodeNestingTooDeep, "$[0]"},
		{arr(str("a"), arr(str("abc"))), Limits{MaxTextLength: 14}, CodeTextTooLong, "$"},
		{arr(str("a"), arr(str("abc"))), Limits{MaxTextLength: 15}, "", ""},
	}
	for i, c := range cases {
		err := CheckValue(c.v, c.lim)
		if codeOf(err) != c.code {
			t.Errorf("%d: got %v, want %s", i, err, c.code)
			continue
		}
		var e *Error
		if errors.As(err, &e) && e.Path != c.path {
			t.Errorf("%d: path %s, want %s", i, e.Path, c.path)
		}
	}
	// An empty record, array or record payload is a level, as when parsing
	// (spec §7): a value built in code and the same value parsed have the
	// same depth.
	empty := Must(NewRecord())
	inRecord := Must(NewRecord(Field{Key: "a", Value: empty}))
	for _, c := range []struct {
		v    Value
		path string
	}{
		{arr(arr()), "$[0]"},
		{inRecord, "$.a"},
		{arr(vrt("T", empty)), "$[0]"},
		{vrt("T", arr()), "$[0]"},
	} {
		one := Limits{MaxDepth: 1}
		text := Canonical(c.v)
		if _, err := ParseWith([]byte(text), one); codeOf(err) != CodeNestingTooDeep {
			t.Errorf("parse %s: %v", text, err)
		}
		if depthOf(c.v) != 2 {
			t.Errorf("depth of %s: %d", text, depthOf(c.v))
		}
		if err := CheckValue(c.v, one); codeOf(err) != CodeNestingTooDeep || err.(*Error).Path != c.path {
			t.Errorf("check %s: %v", text, err)
		}
		if err := CheckValue(c.v, Limits{MaxDepth: 2}); err != nil {
			t.Errorf("check %s at depth 2: %v", text, err)
		}
	}
	for _, v := range []Value{arr(), empty, vrt("T", empty), vrt("T", Must(NewRecord(Field{"a", NumberFromInt(1)})))} {
		if err := CheckValue(v, Limits{MaxDepth: 1}); err != nil || depthOf(v) != 1 {
			t.Errorf("%v at depth 1: %v", v, err)
		}
	}
}

func TestEqualsCompare(t *testing.T) {
	parse := func(s string) Value {
		v, err := Parse([]byte(s))
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
	equal := [][2]string{
		{"1_000", "1000"}, {"0xFF", "255"}, {"1E+05", "1e5"}, {"-0x0", "-0"},
		{`"\u{41}"`, `"A"`}, {`x"0B 34"`, `x"0b34"`}, {"{ a: 1, b: 2 }", "{ b: 2, a: 1 }"},
		{"Tag({ a: 1 })", "Tag { a: 1 }"}, {"[]", "[]"}, {"{}", "{}"},
	}
	for _, c := range equal {
		if a, b := parse(c[0]), parse(c[1]); !Equals(a, b) || Compare(a, b) != 0 {
			t.Errorf("%s = %s", c[0], c[1])
		}
	}
	differ := [][2]string{
		{"1.0", "1"}, {"1e2", "100"}, {`x"41"`, `"A"`}, {`x"01"`, "[1]"}, {"{}", "{ x: None }"},
		{"A", "A(1)"}, {"[1]", "[1, 2]"}, {"{ a: 1 }", "{ b: 1 }"},
	}
	for _, c := range differ {
		if a, b := parse(c[0]), parse(c[1]); Equals(a, b) || Compare(a, b) == 0 {
			t.Errorf("%s ≠ %s", c[0], c[1])
		}
	}
	if Compare(parse("10"), parse("9")) >= 0 || Compare(parse("1"), parse("10")) >= 0 {
		t.Error("order")
	}
	// Built in code and parsed: the same values.
	if !Equals(parse(`{ a: [1, "x"], b: T(x"01") }`), Must(NewRecord(
		Field{"b", vrt("T", Must(NewBytes([]byte{1})))}, Field{"a", arr(NumberFromInt(1), str("x"))}))) {
		t.Error("built and parsed")
	}
}

type oneByteReader struct {
	data []byte
	pos  int
}

func (r *oneByteReader) Read(p []byte) (int, error) {
	if r.pos >= len(r.data) {
		return 0, io.EOF
	}
	p[0] = r.data[r.pos]
	r.pos++
	return 1, nil
}

// CVE-2026-18401 / 68494: 1-byte chunked streaming numbers respect limits.
func TestOsvChunkedStreamingNumbers(t *testing.T) {
	src := &oneByteReader{data: []byte(strings.Repeat("9", 500))}
	r := NewStreamReader(src, StreamOptions{Limits: Limits{MaxTextLength: 32, MaxNumberLength: 10}})
	var err error
	for _, e := range r.All() {
		if e != nil {
			err = e
			break
		}
	}
	if codeOf(err) != CodeTextTooLong || src.pos > 34 {
		t.Fatalf("got code=%s fed=%d, want text-too-long <=34", codeOf(err), src.pos)
	}
	for _, text := range []string{"99999999999,", "99999999999", "0xfffffffffff,"} {
		sr := NewStreamReader(&oneByteReader{data: []byte(text)}, StreamOptions{Limits: Limits{MaxTextLength: 1000, MaxNumberLength: 10}})
		var serr error
		for _, e := range sr.All() {
			if e != nil {
				serr = e
				break
			}
		}
		if codeOf(serr) != CodeNumberTooLong {
			t.Fatalf("%q: got %v, want number-too-long", text, serr)
		}
	}
}

// CVE-2026-89425 / CVE-2025-49128: huge duplicate key produces a bounded error message.
func TestOsvHugeInvalidTokenErrorBounded(t *testing.T) {
	huge := strings.Repeat("a", 1_000_000)
	_, err := Parse([]byte("{ " + huge + ": 1, " + huge + ": 2 }"))
	if codeOf(err) != CodeDuplicateKey {
		t.Fatalf("got %v, want duplicate-key", err)
	}
	if len(err.Error()) >= 512 {
		t.Fatalf("error message too long: %d", len(err.Error()))
	}
}

// TestFormatStream: WithStream writes a comma after a single value too, in
// every layout (spec §11); FormatValue writes one value and ignores it.
func TestFormatStream(t *testing.T) {
	v := vrt("Paged", Must(NewRecord(Field{"n", NumberFromInt(1)})))
	want := map[Layout]string{Pretty: "Paged {\n  n: 1,\n},\n", Compact: "Paged { n: 1 },\n", Minimised: "Paged{n:1},\n"}
	for l, w := range want {
		o := inLayout(l).WithStream(true)
		if got := Must(FormatValues([]Value{v}, o)); string(got) != w {
			t.Errorf("%s FormatValues: %q", l, got)
		}
		if got, err := Format([]byte("Paged { n: 1 }"), o); err != nil || string(got) != w {
			t.Errorf("%s Format: %q %v", l, got, err)
		}
		if got := Must(FormatValue(v, o)); strings.HasSuffix(strings.TrimSuffix(string(got), "\n"), ",") {
			t.Errorf("%s FormatValue: %q", l, got)
		}
		// Two values, or none: as without it.
		if two, plain := Must(FormatValues([]Value{v, v}, o)), Must(FormatValues([]Value{v, v}, inLayout(l))); string(two) != string(plain) {
			t.Errorf("%s: two values %q, %q", l, two, plain)
		}
		if none := Must(FormatValues(nil, o)); len(none) != 0 {
			t.Errorf("%s: no values %q", l, none)
		}
	}
}

// TestFormatComments: where comments and blank lines land, as the other
// formatters put them (found by the differential fuzzer).
func TestFormatComments(t *testing.T) {
	cases := []struct{ in, want string }{
		// A blank line before a record payload's '}' stays, before the comments moved inside.
		{"{b:T(/**/{/**/\n\n}//\n),/**/a:F}//", "{\n  b: T {\n    /**/\n    /**/\n\n    //\n  }, /**/\n  a: F,\n} //\n"},
		{"F,//\nF({a:0/**/\n\n}\n/**/)", "F, //\nF {\n  a: 0, /**/\n\n  /**/\n},\n"},
		// In an empty record payload, a blank line between the comments before and after the braces stays.
		{"T(/**/\n\n{}/*x*/)", "T {\n  /**/\n\n  /*x*/\n}\n"},
		{"E(//\n\n{}//a\n)", "E {\n  //\n\n  //a\n}\n"},
		// A comment after the braces doesn't trail an entry whose line a multi-line comment ends.
		{"N({a:0/*\n*/}//\n)", "N {\n  a: 0, /*\n*/\n  //\n}\n"},
		// A comment after a multi-line comment starts on a later line: it doesn't trail.
		{"N(\"\"\"\n\"\"\")/*\n*///", "N(\"\") /*\n*/\n//\n"},
		{"[A(5)/*\n*/,//c\n\"\"]", "[\n  A(5), /*\n*/\n  //c\n  \"\",\n]\n"},
		// A comma on a line of its own makes no blank line.
		{"\"\"//\n,\n\"\"//", "\"\", //\n\"\", //\n"},
		// A comment between a key and its value moves above the entry, after its blank line.
		{"{b:{b:\"\"},\n\na://\n\"x\"}", "{\n  b: {\n    b: \"\",\n  },\n\n  //\n  a: \"x\",\n}\n"},
	}
	for _, c := range cases {
		got, err := Format([]byte(c.in), DefaultFormatOptions())
		if err != nil || string(got) != c.want {
			t.Errorf("Format(%q) = %q, %v; want %q", c.in, got, err, c.want)
		}
	}
}

func TestFormatValue(t *testing.T) {
	r := Must(NewRecord(
		Field{"n", mustNumber(t, "0xFF")},
		Field{"text", str("a\nb ")},
		Field{"bytes", Must(NewBytes([]byte{0x0b, 0x34}))},
		Field{"content-type", str("x")},
		Field{"shape", vrt("Circle", Must(NewRecord(Field{"r", NumberFromInt(1)})))},
		Field{"pair", vrt("Pair", NumberFromInt(1), str("two"))},
		Field{"none", vrt("None")},
		Field{"list", arr()},
	))
	want := `{
  n: 255,
  text: """
    a
    b\u{20}
    """,
  bytes: x"0b34",
  "content-type": "x",
  shape: Circle {
    r: 1,
  },
  pair: Pair(1, "two"),
  none: None,
  list: [],
}
`
	if got := Must(FormatValue(r, DefaultFormatOptions())); string(got) != want {
		t.Errorf("pretty:\n%s", got)
	}
	got := Must(FormatValues([]Value{r, str("s")}, Minimised.Options()))
	wantMin := `{n:255,text:"a\nb ",bytes:x"0b34","content-type":"x",shape:Circle{r:1},pair:Pair(1,"two"),none:None,list:[]},` + "\n" + `"s",` + "\n"
	if string(got) != wantMin {
		t.Errorf("minimised:\n%s", got)
	}
	// Formatting the output again changes nothing, and it parses back.
	for _, l := range []Layout{Pretty, Compact, Minimised} {
		out := Must(FormatValue(r, inLayout(l)))
		again, err := Format(out, inLayout(l))
		if err != nil || string(again) != string(out) {
			t.Errorf("%s: %s %v", l, again, err)
		}
		back, _ := Parse(out)
		if !Equals(back, r) {
			t.Errorf("%s: parses to another value", l)
		}
	}
	// A number built from another spelling is written normalized.
	if got := Must(FormatValue(arr(mustNumber(t, "1E+05"), mustNumber(t, "0b11")), Compact.Options())); string(got) != "[1e5, 3]\n" {
		t.Errorf("numbers: %q", got)
	}
}

func TestHasComments(t *testing.T) {
	for src, want := range map[string]bool{
		"{ a: 1 }": false, "// c\n1": true, "[1 /* c */]": true, "1 // c": true, `"// no"`: false,
	} {
		if got, err := HasComments([]byte(src)); err != nil || got != want {
			t.Errorf("%q: %v %v", src, got, err)
		}
	}
}
