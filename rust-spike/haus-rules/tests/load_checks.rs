//! Every load check of "Compiling a schema with rules", positive and negative.

use haus_rules::{Code, Error, Rules};

fn compile(src: &str) -> Result<Rules, Error> {
    Rules::compile(src)
}

/// A type `T` whose clause is `where T(s): CONDS`.
fn clause(conds: &str) -> String {
    format!("type T = closed < T String > where T(s): {conds}")
}

fn fails(src: &str, code: Code, needle: &str) {
    match compile(src) {
        Ok(_) => panic!("should fail with {code:?} ({needle}):\n{src}"),
        Err(e) => {
            assert_eq!(e.code, code, "{e}\n{src}");
            assert!(e.message.contains(needle), "message {:?} lacks {needle:?}", e.message);
        }
    }
}

fn loads(src: &str) {
    if let Err(e) = compile(src) {
        panic!("should load: {e}\n{src}");
    }
}

#[test]
fn syntax() {
    fails("fn f( = 1", Code::Syntax, "");
    fails("pattern p = ", Code::Syntax, "");
    fails(&clause("s is \"a\" otherwise"), Code::Syntax, "");
    fails(&clause("s is (\"a\""), Code::Syntax, "");
    fails("pattern p = \"a\" /* open", Code::Syntax, "unterminated");
    loads("// a comment\n/* nested /* comment */ */ pattern p = \"a\"");
}

#[test]
fn reserved_words() {
    for w in ["if", "len", "digit", "alnum", "is", "otherwise", "tag", "by"] {
        fails(&format!("pattern {w} = \"a\""), Code::Syntax, "reserved");
        fails(&clause(&format!("s is {{{w}: digit}}")), Code::Syntax, "reserved");
        fails(&format!("fn f({w}) = 1"), Code::Syntax, "reserved");
    }
    fails("type T = closed < T String > where T(len): len is \"a\"", Code::Syntax, "reserved");
    fails(&clause("s is {_: digit}"), Code::Syntax, "reserved");
}

#[test]
fn place() {
    fails("type T = closed < T String > where U(s): s is \"a\"", Code::Invalid, "no case");
    fails("type T = closed < T String > where T(s, t): s is \"a\"", Code::Invalid, "takes 1");
    fails("type T a = closed < T String > where T(s): s is \"a\"", Code::Invalid, "parameters");
    fails("type T = { a: String } where T(s): s is \"a\"", Code::Invalid, "variant");
    fails("type T = Stream String where T(s): s is \"a\"", Code::Invalid, "variant");
    fails("type T = closed < T String > where T(s): s is \"a\" where T(s): s is \"b\"", Code::Invalid, "second clause");
    fails("type T = closed < T Int64 > where T(n): n is \"a\"", Code::Invalid, "only String");
    fails("type T = closed < T String > ok T(1)", Code::Invalid, "not a value");
    fails("type T = closed < tag upper*3 > ok USD", Code::Invalid, "tag patterns");
    loads("type T = closed < T String > where T(_): \"a\" == \"a\"");
    loads("type T = closed < T String > by \"x\" where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")");
}

#[test]
fn scope() {
    fails(&clause("s is p"), Code::Invalid, "no pattern p");
    fails(&format!("{}\npattern p = \"a\"", clause("s is p")), Code::Invalid, "no pattern p");
    fails(&clause("f(1) == 1"), Code::Invalid, "no function f");
    fails("fn f(x) = f(x)", Code::Invalid, "no function f"); // recursion can't be written
    fails(&clause("x == 1"), Code::Invalid, "not defined");
    fails(&clause("t is \"a\""), Code::Invalid, "not a bound String");
    fails(&clause("s is {x: digit}, has(y)"), Code::Invalid, "not a capture");
    fails("fn f(x, x) = 1", Code::Invalid, "named twice");
    fails("pattern p = \"a\"\npattern p = \"b\"", Code::Invalid, "defined twice");
    fails("fn f(x) = x\n fn g(y) = x", Code::Invalid, "not defined");
    // A named pattern's captures are its own: visible only in its conditions.
    fails(&format!("pattern p = {{x: digit}}\n{}", clause("s is p, x == 1")), Code::Invalid, "not defined");
    loads(&format!("pattern p = {{x: digit}} where x != 0\n{}", clause("s is p \"-\" p")));
    // Captures are in scope after their `is`, not before.
    fails(&clause("x == 1, s is {x: digit}"), Code::Invalid, "not defined");
    fails("fn f(x) = 1\npattern p = \"a\" where s is \"a\"", Code::Invalid, "`is`");
}

#[test]
fn kinds() {
    fails(&clause("s + 1 == 1"), Code::Invalid, "arithmetic");
    fails(&clause("s < \"a\""), Code::Invalid, "compare");
    fails(&clause("len(s) == \"a\""), Code::Invalid, "compare");
    fails(&clause("len(1) == 1"), Code::Invalid, "len");
    fails(&clause("len(s) * len(s) == 1"), Code::Invalid, "literal");
    fails(&clause("len(s) div 0 == 1"), Code::Invalid, "positive literal");
    fails(&clause("len(s) mod -2 == 1"), Code::Invalid, "positive literal");
    fails(&clause("len(s) mod len(s) == 1"), Code::Invalid, "positive literal");
    fails(&clause("len(s) in 1..\"a\""), Code::Invalid, "in ..");
    fails(&clause("len(s) in { 1, \"a\" }"), Code::Invalid, "set");
    fails(&clause("(if len(s) > 1 then s else \"a\") == s"), Code::Invalid, "if chooses");
    fails(&clause("len(s)"), Code::Invalid, "expected Bool");
    fails(&clause("not len(s)"), Code::Invalid, "not");
    fails(&clause("s is {x: digit*2}, (x ?? \"\") == \"a\""), Code::Invalid, "default");
    fails(&clause("s is {x: digit*2 in 1..\"a\"}"), Code::Invalid, "expected Int");
    // A function is checked at each call, for its arguments' kinds.
    fails(&format!("fn inc(x) = x + 1\n{}", clause("inc(s) == 1")), Code::Invalid, "arithmetic");
    loads(&format!("fn inc(x) = x + 1\n{}", clause("inc(len(s)) == 2")));
    loads(&format!("fn same(x) = x\n{}", clause("same(s) == \"a\", same(len(s)) == 1")));
    loads(&clause("len(s) * 3 + 3 * len(s) - -2 * len(s) in { 1, 2 }, s in { \"a\", \"b\" }"));
    loads(&clause("(if len(s) > 1 then 2 else 3) == 2"));
}

#[test]
fn integer_and_text_captures() {
    loads(&clause("s is {x: digit*1..18}, x > 0"));
    fails(&clause("s is {x: digit*19}, x > 0"), Code::Invalid, "compare"); // 19 digits: text
    fails(&clause("s is {x: digit*0..3}, x > 0"), Code::Invalid, "compare"); // may be empty: text
    fails(&clause("s is {x: digit*}, x > 0"), Code::Invalid, "compare"); // unbounded: text
    fails(&clause("s is {x: digit \"a\"}, x > 0"), Code::Invalid, "compare");
    loads(&clause("s is {x: \"0\"..\"5\" digit}, x > 0"));
    fails(&clause("s is {x: alpha in 1..2}"), Code::Invalid, "not an integer capture");
    fails(&clause("s is {x: digit in 5..1}"), Code::Invalid, "empty");
}

#[test]
fn ranges_of_characters() {
    fails(&clause("s is \"A\"..\"z\""), Code::Invalid, "mixes");
    fails(&clause("s is \"a\"..\"F\""), Code::Invalid, "mixes");
    fails(&clause("s is \"+\"..\"-\""), Code::Invalid, "mixes");
    fails(&clause("s is \"z\"..\"a\""), Code::Invalid, "empty");
    fails(&clause("s is \"ab\"..\"c\""), Code::Invalid, "single characters");
    loads(&clause("s is \"é\"..\"ü\" \"0\"..\"9\" \"a\"..\"f\" \"A\"..\"F\""));
}

#[test]
fn captures_in_repetitions() {
    fails(&clause("s is ({x: digit})*2"), Code::Invalid, "inside a repetition");
    fails(&clause("s is ({x: digit} \"-\")*"), Code::Invalid, "inside a repetition");
    fails(&clause("s is ({x: digit})*1"), Code::Invalid, "inside a repetition");
    fails(&format!("pattern p = {{x: digit}}\n{}", clause("s is p*2")), Code::Invalid, "inside a repetition");
    fails(&format!("pattern p = digit where 1 == 1\n{}", clause("s is p*2")), Code::Invalid, "inside a repetition");
    loads(&format!("pattern p = digit\n{}", clause("s is p*2 ({x: digit})? ({y: \"a\"} | \"b\")")));
}

#[test]
fn bound_twice() {
    fails(&clause("s is {x: digit} {x: digit}"), Code::Invalid, "bound twice");
    fails(&clause("s is {x: digit} | {x: alpha}"), Code::Invalid, "bound twice");
    fails(&clause("s is {s: digit}"), Code::Invalid, "bound twice");
    fails(&clause("s is {x: {x: digit}}"), Code::Invalid, "bound twice");
    fails(&clause("s is {x: digit}, s is {x: digit}"), Code::Invalid, "bound twice");
    fails("type T = closed < T String String > where T(s, s): s is \"a\"", Code::Invalid, "bound twice");
}

#[test]
fn absent_captures() {
    fails(&clause("s is {x: digit}?, x == 1"), Code::Invalid, "may be absent");
    fails(&clause("s is ({x: digit} | \"a\"), x == 1"), Code::Invalid, "may be absent");
    fails(&clause("s is {x: digit}?, not has(x) or x != 4"), Code::Invalid, "may be absent"); // no narrowing
    fails(&format!("fn f(v) = v\n{}", clause("s is {x: digit}?, f(x) == 1")), Code::Invalid, "may be absent");
    loads(&clause("s is {x: digit}?, has(x), (x ?? 0) != 4"));
    loads(&clause("s is ({x: digit} | {x2: alpha}), has(x) or has(x2)"));
    loads(&clause("s is ({x: digit} {y: alpha})?, (x ?? 0) == 1, (y ?? \"\") == \"a\""));
    loads(&clause("s is {x: digit} ({y: alpha} | {z: alpha digit}) {w: digit}, x == 1, w == 2"));
}

#[test]
fn unused_functions() {
    fails("fn f(x) = x", Code::Invalid, "not called");
    fails(&format!("fn f(x) = x\nfn g(x) = f(x)\n{}", clause("s == \"a\"")), Code::Invalid, "not called");
    loads(&format!("fn f(x) = x\nfn g(x) = f(x)\n{}", clause("g(len(s)) == 1")));
    loads(&format!("fn f(x) = x\npattern p = {{d: digit}} where f(d) == 1\n{}", clause("s == \"a\"")));
    loads(&format!("fn c() = 5\n{}", clause("s is {d: digit in 0..c()}")));
}

#[test]
fn size_limits() {
    // Positions: 1024, or 256 with captures or conditions.
    loads(&clause("s is digit*255 digit*255 digit*255 digit*255 digit*4"));
    fails(&clause("s is digit*255 digit*255 digit*255 digit*255 digit*5"), Code::TooLarge, "1025 positions");
    loads(&clause("s is {x: alpha} alpha*255"));
    fails(&clause("s is {x: alpha} alpha*255 alpha"), Code::TooLarge, "257 positions");
    fails(
        &format!("pattern p = alpha*255 alpha alpha where 1 == 1\n{}", clause("s == \"a\"")),
        Code::TooLarge,
        "257 positions",
    );
    // Counted without expanding: a count of counts.
    fails(&clause("s is ((digit*255)*255)*255"), Code::TooLarge, "positions");
    // A repetition's count.
    fails(&clause("s is digit*256"), Code::TooLarge, "count above 255");
    fails(&clause("s is digit*0..256"), Code::TooLarge, "count above 255");
    loads(&clause("s is \"a\"*255"));
    // Captures: 32.
    let caps = |n: usize| (0..n).map(|i| format!("{{c{i}: \"a\"}}")).collect::<Vec<_>>().join(" ");
    loads(&clause(&format!("s is {}", caps(32))));
    fails(&clause(&format!("s is {}", caps(33))), Code::TooLarge, "captures");
    // A named pattern with conditions counts as one.
    let named = "pattern p = {a: \"a\"} {b: \"b\"} where a == \"a\"\n";
    loads(&format!("{named}{}", clause(&format!("s is {} p", caps(31)))));
    fails(&format!("{named}{}", clause(&format!("s is {} p p", caps(31)))), Code::TooLarge, "captures");
    // Nesting: 128.
    let nest = |n: usize| format!("{}\"a\"{}", "(".repeat(n), ")".repeat(n));
    loads(&clause(&format!("s is {}", nest(126))));
    fails(&clause(&format!("s is {}", nest(128))), Code::TooLarge, "128");
    let nots = |n: usize| format!("{}s == \"a\"", "not ".repeat(n));
    loads(&clause(&nots(126)));
    fails(&clause(&nots(128)), Code::TooLarge, "128");
}

#[test]
fn condition_nodes_without_inlining() {
    // Each level doubles the inlined size; 40 levels inline to 2^40 nodes but are
    // counted arithmetically, so the error comes at once.
    let mut src = String::from("fn f0(x) = x + x\n");
    for i in 1..40 {
        src += &format!("fn f{i}(x) = f{}(x) + f{}(x)\n", i - 1, i - 1);
    }
    let t = std::time::Instant::now();
    fails(&format!("{src}{}", clause("f39(len(s)) == 1")), Code::TooLarge, "4096 nodes");
    assert!(t.elapsed().as_millis() < 500, "took {:?}", t.elapsed());
    // At the limit: f9(x) is 2^10 x's and 2^10 − 1 additions, so f9(len(s)) == 1
    // is 1 + (2^10 × 2 − 1) + 1 = 2049 nodes; twice that is 4098.
    let mut src = String::from("fn f0(x) = x + x\n");
    for i in 1..10 {
        src += &format!("fn f{i}(x) = f{}(x) + f{}(x)\n", i - 1, i - 1);
    }
    loads(&format!("{src}{}", clause("f9(len(s)) == 1")));
    fails(&format!("{src}{}", clause("f9(len(s)) == 1, f9(len(s)) == 1")), Code::TooLarge, "4096 nodes");
    loads(&format!("{src}{}", clause("f9(len(s)) == 1, len(s) + len(s) + len(s) + len(s) + len(s) > 0")));
}

#[test]
fn kind_checks_are_memoized() {
    // Kinds are checked "as if inlined", before the size check: per (function,
    // argument kinds), not per call, or this would take 2^40 steps.
    let mut src = String::from("fn f0(x) = x + x\n");
    for i in 1..40 {
        src += &format!("fn f{i}(x) = f{}(x) + f{}(x)\n", i - 1, i - 1);
    }
    let t = std::time::Instant::now();
    fails(&format!("{src}{}", clause("f39(s) == 1")), Code::Invalid, "arithmetic");
    assert!(t.elapsed().as_millis() < 500);
}

#[test]
fn intervals() {
    loads(&clause("s is {x: digit*18}, x * 9 > 0"));
    fails(&clause("s is {x: digit*18}, x * 10 > 0"), Code::Invalid, "64 bits");
    fails(&clause("s is {x: digit*18}, x + 9000000000000000000 > 0"), Code::Invalid, "64 bits");
    fails(&clause("len(s) * 1000000000000 > 0"), Code::Invalid, "64 bits"); // len is at most 16 Mi
    loads(&clause("len(s) * 100000000000 > 0"));
    // An intermediate value counts, even if the end result fits.
    fails(&clause("s is {x: digit*18}, x * 10 div 10 > 0"), Code::Invalid, "64 bits");
    // A declared range is the interval.
    loads(&clause("s is {x: digit*18 in 0..1000}, x * 1000000000000000 > 0"));
    // Range ends are constant expressions, checked too.
    fails(&clause("s is {x: digit in 0..9223372036854775807 + 1}"), Code::Invalid, "64 bits");
    loads(&clause("s is {x: digit*16 in 1..9007199254740991 div 86400}"));
    // Through a function, per call.
    loads(&format!("fn sec(d) = d * 86400\n{}", clause("s is {d: digit*5}, sec(d) > 0")));
    fails(&format!("fn sec(d) = d * 86400\n{}", clause("s is {d: digit*18}, sec(d) > 0")), Code::Invalid, "64 bits");
    // `??` widens to its default; `if` takes both branches; mod is 0..k-1.
    fails(&clause("s is {x: digit*18 in 1..9}?, (x ?? -9223372036854775807) - 2 > 0"), Code::Syntax, "literal");
    loads(&clause("s is {x: digit*18}, (x mod 7) * 1000000000000000000 >= 0"));
    fails(&clause("s is {x: digit*18}, (x mod 11) * 1000000000000000000 >= 0"), Code::Invalid, "64 bits");
    fails(&clause("s is {x: digit*18}, (if x > 1 then x * 9 else 0) + x > 0"), Code::Invalid, "64 bits");
}

#[test]
fn expanded_size_is_bounded() {
    // Patterns of empty texts have no positions; counts of them must still not expand forever.
    let src = "pattern e = (\"\" \"\")*255\npattern e2 = e*255\npattern e3 = e2*255\n";
    let t = std::time::Instant::now();
    fails(&format!("{src}{}", clause("s is e3*255")), Code::TooLarge, "expands");
    assert!(t.elapsed().as_millis() < 500);
}

#[test]
fn all_patterns_unambiguous_even_unused() {
    fails("pattern p = digit* digit*", Code::Invalid, "ambiguous");
}
