//! Every load check of "Compiling a schema with rules" (draft 3), positive and negative.

mod common;

use common::{Code, Error, Rules};

fn compile(src: &str) -> Result<Rules, Error> {
    Rules::compile(src)
}

/// A rule type `T` (with `by` and examples) whose clause is `where T(s): CONDS`.
fn clause(conds: &str) -> String {
    format!("type T = closed < T String > by \"t\" where T(s): {conds} ok T(\"a\") bad T(\"b\")")
}

fn fails(src: &str, code: Code, needle: &str) {
    match compile(src) {
        Ok(_) => panic!("should fail with {code:?} ({needle}):\n{src}"),
        Err(e) => {
            // The needle says what the error is about; messages are informative (spec §17).
            assert_eq!(e.code, code, "{e} ({needle})\n{src}");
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
    // No blanks inside `p*n..m` and `"a".."f"`.
    fails(&clause("s is digit *4"), Code::Syntax, "blank");
    fails(&clause("s is digit* 4"), Code::Syntax, "blank");
    fails(&clause("s is digit*1 ..4"), Code::Syntax, "blank");
    fails(&clause("s is digit*1.. 4"), Code::Syntax, "blank");
    fails(&clause("s is digit ?"), Code::Syntax, "blank");
    fails(&clause("s is \"a\" ..\"f\""), Code::Syntax, "blank");
    fails(&clause("s is \"a\".. \"f\""), Code::Syntax, "blank");
    loads(&clause("s is digit*1..4 \"a\"..\"f\"? \"x\"* \"y\""));
    // Trailing commas after the last condition, everywhere.
    loads(&format!("pattern p = {{d: digit in 0..9}} where d != 1,\n{}", clause("s is p, len(s) > 0,")));
}

#[test]
fn reserved_words() {
    for w in ["if", "len", "digit", "alnum", "is", "otherwise", "tag", "by", "chars"] {
        fails(&format!("pattern {w} = \"a\""), Code::Syntax, "reserved");
        fails(&clause(&format!("s is {{{w}: digit}}")), Code::Syntax, "reserved");
        fails(&format!("fn f({w}) = 1"), Code::Syntax, "reserved");
        fails(&format!("chars {w} = \"a\""), Code::Syntax, "reserved");
    }
    // `class` is no word: an ordinary name, also of a capture.
    loads(&clause("s is {class: digit}, len(class) == 1"));
    loads(&format!("chars class = \"a\"..\"f\"\n{}", clause("s is class*2")));
    fails(
        "type T = closed < T String > by \"t\" where T(len): len is \"a\" ok T(\"a\") bad T(\"b\")",
        Code::Syntax,
        "reserved",
    );
    fails(&clause("s is {_: digit}"), Code::Syntax, "reserved");
}

#[test]
fn by_and_examples() {
    fails("type T = closed < T String > where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")", Code::Syntax, "`by`");
    fails("type T = closed < T String > ok T(\"a\")", Code::Syntax, "`by`");
    fails("type T = closed < T String > by \"t\" where T(s): s is \"a\"", Code::Syntax, "example");
    fails("type T = closed < T String > by \"t\" ok T(\"a\") bad T(\"b\")", Code::Invalid, "no clause");
    fails("type T = closed < T String > by \"t\" where T(s): s is \"a\" ok T(\"a\")", Code::Invalid, "no `bad`");
    fails("type T = closed < T String > by \"t\" where T(s): s is \"a\" bad T(\"a\")", Code::Invalid, "no `ok`");
    fails(
        "type T = closed < T String > by \"t\" where T(s): s is \"a\" ok T(1) bad T(\"b\")",
        Code::Invalid,
        "not a value",
    );
    fails(
        "type T = closed < T String > by \"t\" where T(s): s is \"a\" ok U(\"a\") bad T(\"b\")",
        Code::Invalid,
        "not a value",
    );
    let many = (0..65).map(|_| "ok T(\"a\")").collect::<Vec<_>>().join(" ");
    fails(
        &format!("type T = closed < T String > by \"t\" where T(s): s is \"a\" {many} bad T(\"b\")"),
        Code::TooLarge,
        "64",
    );
    loads("type T = closed < T String >");
}

#[test]
fn place() {
    let rule = |shape: &str, binder: &str| {
        format!("type T{shape} by \"t\" where {binder}: s is \"a\" ok T(\"a\") bad T(\"b\")")
    };
    fails(&rule(" = closed < T String >", "U(s)"), Code::Invalid, "no case");
    fails(&rule(" = closed < T String >", "T(s, t)"), Code::Invalid, "takes 1");
    fails(&rule(" a = closed < T String >", "T(s)"), Code::Invalid, "parameters");
    fails(&rule(" = { a: String }", "T(s)"), Code::Invalid, "variant");
    fails(&rule(" = Stream String", "T(s)"), Code::Invalid, "variant");
    fails(&rule(" = closed < T Int64 >", "T(s)"), Code::Invalid, "only String");
    loads(&rule(" = < T String >", "T(s)")); // open variants may carry a rule
    fails(
        "type T = closed < T String > by \"t\" where T(s): s is \"a\" where T(s): s is \"b\" ok T(\"a\") bad T(\"b\")",
        Code::Invalid,
        "second clause",
    );
    loads("type C = < > by \"t\" where tag is upper*3 ok EUR bad Eur"); // tests/tag_clauses.rs
    loads("type T = closed < T String > by \"t\" where T(_): \"a\" == \"a\" ok T(\"a\") bad T(\"b\")");
}

#[test]
fn scope() {
    fails(&clause("s is p"), Code::Invalid, "no pattern or character set p");
    fails(&format!("{}\npattern p = \"a\"", clause("s is p")), Code::Invalid, "no pattern or character set p");
    fails(&clause("f(1) == 1"), Code::Invalid, "no function f");
    fails("fn f(x) = f(x)", Code::Invalid, "no function f"); // recursion can't be written
    fails(&clause("x == 1"), Code::Invalid, "not defined");
    fails(&clause("t is \"a\""), Code::Invalid, "not a bound String");
    fails(&clause("s is {x: digit}, has(y)"), Code::Invalid, "not a capture");
    fails("fn f(x, x) = 1", Code::Invalid, "named twice");
    fails("pattern p = \"a\"\npattern p = \"b\"", Code::Invalid, "defined twice");
    fails("chars p = \"a\"\npattern p = \"b\"", Code::Invalid, "defined twice"); // one namespace
    fails("fn f(x) = x\n fn g(y) = x", Code::Invalid, "not defined");
    // A named pattern's captures are its own: visible only in its conditions.
    fails(&format!("pattern p = {{x: digit in 0..9}}\n{}", clause("s is p, x == 1")), Code::Invalid, "not defined");
    loads(&format!("pattern p = {{x: digit in 0..9}} where x != 0\n{}", clause("s is p \"-\" p")));
    // Captures are in scope after their `is`, not before.
    fails(&clause("x == 1, s is {x: digit in 0..9}"), Code::Invalid, "not defined");
    fails("pattern p = \"a\" where s is \"a\"", Code::Invalid, "`is`");
    // Unused named patterns and character sets are allowed (functions are not).
    loads("pattern p = \"a\"\nchars c = \"x\"");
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
    fails(&clause("s is {x: digit*2 in 0..99}?, (x ?? \"\") == \"a\""), Code::Invalid, "default");
    fails(&clause("s is {x: digit*2 in 1..\"a\"}"), Code::Invalid, "expected Int");
    // A function's parameters take the kinds of its first call's arguments,
    // where its body is checked for kinds; every later call passes the same.
    fails(&format!("fn inc(x) = x + 1\n{}", clause("inc(s) == 1")), Code::Invalid, "arithmetic");
    loads(&format!("fn inc(x) = x + 1\n{}", clause("inc(len(s)) == 2")));
    loads(&format!("fn same(x) = x\n{}", clause("same(len(s)) == 1, same(3) == 2")));
    fails(&format!("fn same(x) = x\n{}", clause("same(s) == \"a\", same(len(s)) == 1")), Code::Invalid, "kinds");
    fails(&format!("fn k(x) = 1 > 0\n{}", clause("k(len(s)) and k(s)")), Code::Invalid, "unused parameter");
    loads(&format!("fn five() = 5\n{}", clause("len(s) < five()")));
    loads(&clause("len(s) * 3 + 3 * len(s) - -2 * len(s) in { 1, -2 }, s in { \"a\", \"b\" }"));
    loads(&clause("(if len(s) > 1 then 2 else 3) == 2"));
}

#[test]
fn integer_captures_are_explicit() {
    loads(&clause("s is {x: digit*1..18 in 0..5}, x > 0"));
    fails(&clause("s is {x: digit*2}, x > 0"), Code::Invalid, "compare"); // no `in`: text
    loads(&clause("s is {d: digit*0..8}, len(d) <= 8, d != \"0\"")); // text, which `len` measures
    fails(&clause("s is {x: digit*19 in 0..5}"), Code::TooLarge, "18 digits");
    fails(&clause("s is {x: digit*1.. in 0..5}"), Code::TooLarge, "18 digits");
    fails(&clause("s is {x: digit* in 0..5}"), Code::Invalid, "at least one"); // both broken: the first check wins
    fails(&clause("s is {x: digit*0..3 in 0..5}"), Code::Invalid, "at least one");
    fails(&clause("s is {x: digit \"a\" in 0..5}"), Code::Invalid, "only digits");
    fails(&clause("s is {x: alpha in 1..2}"), Code::Invalid, "only digits");
    fails(&clause("s is {x: digit in 5..1}"), Code::Invalid, "empty");
    loads(&clause("s is {x: \"0\"..\"5\" digit in 0..59}, x > 0"));
    loads("chars d = \"0\"..\"7\"\n".to_string().as_str());
    loads(&format!("chars oct = \"0\"..\"7\"\n{}", clause("s is {x: oct*3 in 0..777}, x > 0")));
}

#[test]
fn ranges_of_characters() {
    fails(&clause("s is \"A\"..\"z\""), Code::Invalid, "mixes");
    fails(&clause("s is \"a\"..\"F\""), Code::Invalid, "mixes");
    fails(&clause("s is \"+\"..\"-\""), Code::Invalid, "mixes");
    fails(&clause("s is \"z\"..\"a\""), Code::Invalid, "empty");
    fails(&clause("s is \"ab\"..\"c\""), Code::Invalid, "one character");
    loads(&clause("s is \"é\"..\"ü\" \"0\"..\"9\" \"a\"..\"f\" \"A\"..\"F\""));
}

#[test]
fn character_sets() {
    let hex = "chars hex = digit | \"a\"..\"f\" | \"A\"..\"F\"\n";
    loads(&format!("{hex}{}", clause("s is hex*4")));
    fails(&format!("{hex}{}", clause("s is hex | digit")), Code::Invalid, "ambiguous");
    loads(&format!("{hex}chars hexl = hex | \"x\"\n{}", clause("s is hexl")));
    fails("chars c = \"ab\"", Code::Invalid, "one character");
    fails("chars c = \"A\"..\"z\"", Code::Invalid, "mixes");
    fails("pattern p = \"a\"\nchars c = p", Code::Invalid, "no character set p");
    fails("chars c = d\nchars d = \"a\"", Code::Invalid, "no character set d");
    fails(&format!("{}\nchars hex = digit", clause("s is hex")), Code::Invalid, "no pattern or character set hex");
    // One position per character: 300 character sets of 4 alternatives would be 1,200 positions as patterns.
    let alts = "chars k = digit | upper | lower | \"_\"\n";
    loads(&format!("{alts}{}", clause("s is k*255 k*255 k*255 k*255 k*4")));
}

#[test]
fn captures_in_repetitions() {
    fails(&clause("s is ({x: digit})*2"), Code::Invalid, "inside a repetition");
    fails(&clause("s is ({x: digit} \"-\")*"), Code::Invalid, "inside a repetition");
    fails(&clause("s is ({x: digit})*1"), Code::Invalid, "inside a repetition");
    fails(&clause("s is ({x: digit})*0..1"), Code::Invalid, "inside a repetition");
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
    fails(
        "type T = closed < T String String > by \"t\" where T(s, s): s is \"a\" ok T(\"a\", \"b\") bad T(\"b\", \"c\")",
        Code::Invalid,
        "bound twice",
    );
}

#[test]
fn absent_captures() {
    fails(&clause("s is {x: digit in 0..9}?, x == 1"), Code::Invalid, "may be absent");
    fails(&clause("s is ({x: digit in 0..9} | \"a\"), x == 1"), Code::Invalid, "may be absent");
    fails(&clause("s is {x: digit in 0..9}?, not has(x) or x != 4"), Code::Invalid, "may be absent"); // no narrowing
    fails(&format!("fn f(v) = v\n{}", clause("s is {x: digit in 0..9}?, f(x) == 1")), Code::Invalid, "may be absent");
    fails(&format!("fn f(v) = has(v)\n{}", clause("s is {x: digit in 0..9}?, f(1)")), Code::Invalid, "not a capture");
    loads(&clause("s is {x: digit in 0..9}?, has(x), (x ?? 0) != 4, (x ?? -1) != -1"));
    loads(&clause("s is ({x: digit} | {x2: alpha}), has(x) or has(x2)"));
    loads(&clause("s is ({x: digit in 0..9} {y: alpha})?, (x ?? 0) == 1, (y ?? \"\") == \"a\""));
    loads(&clause("s is {x: digit in 0..9} ({y: alpha} | {z: alpha digit}) {w: digit in 0..9}, x == 1, w == 2"));
}

#[test]
fn unused_functions() {
    fails("fn f(x) = x", Code::Invalid, "not called");
    fails(&format!("fn f(x) = x\nfn g(x) = f(x)\n{}", clause("s == \"a\"")), Code::Invalid, "not called");
    loads(&format!("fn f(x) = x\nfn g(x) = f(x)\n{}", clause("g(len(s)) == 1")));
    loads(&format!("fn f(x) = x\npattern p = {{d: digit in 0..9}} where f(d) == 1\n{}", clause("s == \"a\"")));
    loads(&format!("fn c() = 5\n{}", clause("s is {d: digit in 0..c()}")));
}

#[test]
fn size_limits() {
    // Positions: 1024, or 256 with captures or named-pattern conditions inside.
    loads(&clause("s is digit*255 digit*255 digit*255 digit*255 digit*4"));
    fails(&clause("s is digit*255 digit*255 digit*255 digit*255 digit*5"), Code::TooLarge, "1025 positions");
    loads(&clause("s is {x: alpha} alpha*255"));
    fails(&clause("s is {x: alpha} alpha*255 alpha"), Code::TooLarge, "257 positions");
    fails(
        &format!("pattern p = alpha*255 alpha alpha where 1 == 1\n{}", clause("s == \"a\"")),
        Code::TooLarge,
        "257 positions",
    );
    // A clause's own conditions don't make its pattern one "with conditions".
    loads(&clause("s is alpha*255 alpha*255, len(s) > 1"));
    // Counted without expanding: a count of counts.
    fails(&clause("s is ((digit*255)*255)*255"), Code::TooLarge, "positions");
    // A repetition's count.
    fails(&clause("s is digit*256"), Code::TooLarge, "count above 255");
    fails(&clause("s is digit*0..256"), Code::TooLarge, "count above 255");
    fails(&clause("s is digit*3..2"), Code::Invalid, "below its lower end");
    loads(&clause("s is \"a\"*255"));
    // Captures of one `is`: 32, inner captures and one marker per named pattern with conditions included.
    let caps = |n: usize| (0..n).map(|i| format!("{{c{i}: \"a\"}}")).collect::<Vec<_>>().join(" ");
    loads(&clause(&format!("s is {}", caps(32))));
    fails(&clause(&format!("s is {}", caps(33))), Code::TooLarge, "captures");
    let named = "pattern p = {a: \"a\"} {b: \"b\"} where a == \"a\"\n"; // 2 captures + 1 marker
    loads(&format!("{named}{}", clause(&format!("s is {} p", caps(29)))));
    fails(&format!("{named}{}", clause(&format!("s is {} p", caps(30)))), Code::TooLarge, "captures");
    let plain = "pattern q = {a: \"a\"} {b: \"b\"}\n"; // 2 captures, no marker
    loads(&format!("{plain}{}", clause(&format!("s is {} q", caps(30)))));
    // Per `is`, not per clause.
    loads(&clause(&format!("s is {}, s is {}", caps(20), caps(20).replace("{c", "{d"))));
    // Nesting: 128 levels (groups, captures, parentheses, call arguments, not, unary -, if).
    let nest = |n: usize| format!("{}\"a\"{}", "(".repeat(n), ")".repeat(n));
    loads(&clause(&format!("s is {}", nest(128))));
    fails(&clause(&format!("s is {}", nest(129))), Code::TooLarge, "128");
    let nots = |n: usize| format!("{}s == \"a\"", "not ".repeat(n));
    loads(&clause(&nots(128)));
    fails(&clause(&nots(129)), Code::TooLarge, "128");
    let caps_nest =
        |n: usize| format!("{}\"a\"{}", (0..n).map(|i| format!("{{n{i}: ")).collect::<String>(), "}".repeat(n));
    fails(&clause(&format!("s is {}", caps_nest(129))), Code::TooLarge, "128");
}

#[test]
fn kinds_are_linear_in_the_rules() {
    // The chain of clean-rooms [36]: each f_i calls f_(i-1) with its arguments
    // reordered two ways; with three kinds among nine arguments, a kind check
    // per combination of argument kinds was exponential. The second call of
    // f1 passes other kinds than its first: one kind error, found at once.
    let ps = (1..=9).map(|i| format!("a{i}")).collect::<Vec<_>>();
    let swapped = [&ps[1], &ps[0]].into_iter().chain(&ps[2..]).cloned().collect::<Vec<_>>().join(", ");
    let rotated = ps[1..].iter().chain(&ps[..1]).cloned().collect::<Vec<_>>().join(", ");
    let mut src = format!("fn f1({}) = 1 > 0\n", ps.join(", "));
    for i in 2..=40 {
        src += &format!("fn f{i}({}) = f{}({swapped}) and f{}({rotated})\n", ps.join(", "), i - 1, i - 1);
    }
    src += "type T = closed < T String Float64 > by \"t\"\n  where T(s, x): f40(s, len(s), x, s, len(s), x, s, len(s), x)\n  ok T(\"a\", 1.0) bad T(\"\", 1.0)";
    let start = std::time::Instant::now();
    fails(&src, Code::Invalid, "f1 takes other kinds at its second call");
    assert!(start.elapsed() < std::time::Duration::from_millis(500), "took {:?}", start.elapsed());
}

#[test]
fn references_and_calls_nest() {
    // Each reference to a named pattern and each call counts one level.
    let chain = |n: usize| {
        let mut src = String::from("pattern p0 = \"a\"\n");
        for i in 1..=n {
            src += &format!("pattern p{i} = p{}\n", i - 1);
        }
        src
    };
    loads(&chain(128));
    fails(&chain(129), Code::TooLarge, "nested more than 128 levels deep");
    let calls = |n: usize| {
        let mut src = String::from("fn f0(x) = x\n");
        for i in 1..=n {
            src += &format!("fn f{i}(x) = f{}(x)\n", i - 1);
        }
        format!("{src}{}", clause(&format!("f{n}(s) == \"a\"")))
    };
    loads(&calls(127)); // the clause's call is one more level: 128
    fails(&calls(128), Code::TooLarge, "nested more than 128 levels deep");
    // Source nesting and references add up: 127 groups around a reference to a pattern nested 1 deep.
    let deep =
        |groups: usize| format!("pattern a = (\"a\")\npattern b = {}a{}", "(".repeat(groups), ")".repeat(groups));
    loads(&deep(126)); // 126 + 1 + 1 = 128
    fails(&deep(127), Code::TooLarge, "nested more than 128 levels deep");
    // Reported in source order, as a step-4 error of the definition that exceeds it.
    fails(&format!("pattern q = digit* digit*\n{}", chain(129)), Code::Invalid, "ambiguous");
}

/// `(((e)))`: `n` parentheses around `e`.
fn parens(n: usize, e: &str) -> String {
    format!("{}{e}{}", "(".repeat(n), ")".repeat(n))
}

#[test]
fn arguments_nest_at_their_parameter() {
    // fn f1(x) = x, fn f_i(x) = f_(i-1)(x): f_n(a) has n + depth(a) levels.
    let chain = |n: usize, arg: &str| {
        let fns: String = (2..=n).map(|i| format!("fn f{i}(x) = f{}(x)\n", i - 1)).collect();
        format!("fn f1(x) = x\n{fns}{}", clause(&format!("f{n}({arg}) > 0")))
    };
    let deep = "nested more than 128 levels deep";
    loads(&chain(128, "1"));
    fails(&chain(129, "1"), Code::TooLarge, deep);
    loads(&chain(127, "len(s)"));
    fails(&chain(128, "len(s)"), Code::TooLarge, deep); // 129
    fails(&chain(128, "(len(s))"), Code::TooLarge, deep); // 130
    fails(&chain(127, "(len(s))"), Code::TooLarge, deep); // 129
    fails(&chain(127, "((len(s)))"), Code::TooLarge, deep); // 130
    // No extra level for the argument list: 1 + 126 + 1.
    loads(&chain(1, &parens(126, "len(s)")));
    fails(&chain(1, &parens(127, "len(s)")), Code::TooLarge, deep);
    // At the parameter's place, not where written: 60 levels around x, 67 in the argument.
    let used = |n: usize| format!("fn f(x) = {}\n{}", parens(60, "x"), clause(&format!("f({}) > 0", parens(n, "1"))));
    loads(&used(67)); // 1 + 60 + 67 = 128
    fails(&used(68), Code::TooLarge, deep);
}

#[test]
fn unused_arguments_count_once_as_written() {
    let nots = |n: usize| format!("{}s == \"a\"", "not ".repeat(n));
    let deep = "nested more than 128 levels deep";
    // Nesting: at the call, the call's level plus the argument's own depth.
    let unused = |arg: &str| format!("fn f(a) = 1 > 0\n{}", clause(&format!("f({arg})")));
    loads(&unused(&nots(127)));
    fails(&unused(&nots(128)), Code::TooLarge, deep);
    let negs = |n: usize| format!("{}1{}", "-(".repeat(n), ")".repeat(n));
    fails(&unused(&negs(150)), Code::TooLarge, deep); // 300 levels
    // Passed on to a function that doesn't use it: counted at that call, inside the body.
    let passed = |n: usize| {
        let f = format!("fn g(a) = 1 > 0\nfn f(x) = {}g(x)\n", "not ".repeat(10));
        format!("{f}{}", clause(&format!("f({})", nots(n))))
    };
    loads(&passed(116)); // 1 + 10 + 1 + 116 = 128
    fails(&passed(117), Code::TooLarge, deep);
    // Nodes: `1 > 0` is 3, the argument `len(s) in { … }` 3 + its literals.
    let set = |n: usize| (0..n).map(|i| i.to_string()).collect::<Vec<_>>().join(", ");
    for prefix in ["fn f(a) = 1 > 0\n", "fn g(a) = 1 > 0\nfn f(x) = g(x)\n"] {
        let src = |n: usize| format!("{prefix}{}", clause(&format!("f(len(s) in {{ {} }})", set(n))));
        loads(&src(4090)); // 3 + 3 + 4090 = 4096
        fails(&src(4091), Code::TooLarge, "4096 nodes");
    }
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
    // Every literal of a set counts 1.
    let set = |n: usize| (0..n).map(|i| i.to_string()).collect::<Vec<_>>().join(", ");
    loads(&clause(&format!("len(s) in {{ {} }}", set(4093)))); // 1 + 2 + 4093 = 4096
    fails(&clause(&format!("len(s) in {{ {} }}", set(4094))), Code::TooLarge, "4096 nodes");
    // A named pattern's conditions and capture ranges count at each use (§7.4).
    let p = format!("pattern p = {{d: digit in 0..9}} where d in {{ {} }}\n", set(2043)); // 1 + 1 + 2043 + 2 = 2047
    loads(&format!("{p}{}", clause("s is p p")));
    fails(&format!("{p}{}", clause("s is p p p")), Code::TooLarge, "4096 nodes");
}

#[test]
fn kind_checks_are_memoized() {
    // Kinds are checked per (function, argument kinds), not per call: this would take 2^40 steps.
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
    let d18 = "{x: digit*18 in 0..999999999999999999}";
    loads(&clause(&format!("s is {d18}, x * 9 > 0")));
    fails(&clause(&format!("s is {d18}, x * 10 > 0")), Code::Invalid, "64 bits");
    fails(&clause(&format!("s is {d18}, x + 9000000000000000000 > 0")), Code::Invalid, "64 bits");
    fails(&clause("len(s) * 1000000000000 > 0"), Code::Invalid, "64 bits"); // len is at most 16 Mi
    loads(&clause("len(s) * 100000000000 > 0"));
    // An intermediate value counts, even if the end result fits.
    fails(&clause(&format!("s is {d18}, x * 10 div 10 > 0")), Code::Invalid, "64 bits");
    // The declared range is the interval.
    loads(&clause("s is {x: digit*18 in 0..1000}, x * 1000000000000000 > 0"));
    // Range ends are constant expressions, checked too.
    fails(&clause("s is {x: digit in 0..9223372036854775807 + 1}"), Code::Invalid, "64 bits");
    loads(&clause("s is {x: digit*16 in 1..9007199254740991 div 86400}"));
    // Through a function, per call.
    loads(&format!("fn sec(d) = d * 86400\n{}", clause("s is {d: digit*5 in 0..99999}, sec(d) > 0")));
    fails(
        &format!("fn sec(d) = d * 86400\n{}", clause(&format!("s is {}, sec(x) > 0", d18))),
        Code::Invalid,
        "64 bits",
    );
    // `??` widens to its default; `if` takes both branches; mod is 0..k-1.
    fails(&clause("s is {x: digit in 1..9}?, (x ?? -9223372036854775807) - 2 > 0"), Code::Invalid, "64 bits");
    loads(&clause(&format!("s is {d18}, (x mod 7) * 1000000000000000000 >= 0")));
    fails(&clause(&format!("s is {d18}, (x mod 11) * 1000000000000000000 >= 0")), Code::Invalid, "64 bits");
    fails(&clause(&format!("s is {d18}, (if x > 1 then x * 9 else 0) + x > 0")), Code::Invalid, "64 bits");
}

#[test]
fn expanded_size_is_bounded() {
    // `""` has no positions; counts of it still count as nodes (65,536).
    let src = "pattern e = (\"\" \"\")*255\npattern e2 = e*255\npattern e3 = e2*255\n";
    let t = std::time::Instant::now();
    fails(src, Code::TooLarge, "expands");
    assert!(t.elapsed().as_millis() < 500);
}

#[test]
fn the_shape_is_parsed_by_the_schema_grammar() {
    let with = |shape: &str| format!("type T0 = {shape} by \"t\" where T0(s): s is \"a\" ok T0(\"a\") bad T0(\"b\")");
    for bad in [
        "closed( < T0 String >",
        "closed < T0} String >",
        "close d < T0 String >",
        "closed < T0 String |>",
        "closed < T0 (String >",
        "( closed < T0 String >",
        "closed < T0 String.. >",
        "closed < T0 S,tring >",
    ] {
        fails(&with(bad), Code::Syntax, "");
    }
    loads(&with("closed < T0 String >"));
    loads(&with("< | T0 String | U { a: Int, b?: Array (Maybe String), ...Base } | @deprecated V >"));
    loads("type R = closed { a: String, \"b c\" ?: Int, }\ntype A = Map String (Array Int)");
}

#[test]
fn examples_are_haus_values() {
    let ex = |ok: &str| format!("type T = closed < T String > by \"t\" where T(s): s is \"a\" ok {ok} bad T(\"b\")");
    // Not valid haus: a syntax error (numbers by spec/grammar.ebnf `number`).
    for bad in [
        "007",
        "1_",
        "1a",
        "0x",
        "1e",
        "1__0",
        "0b12",
        "T(01)",
        "1.5.5",
        "- 1",
        "T(\"a\"",
        "1(\"ba\")",
        "T(\"aa\")..",
        "T()",
        "T\"a\")",
        "(T(\"a\")",
    ] {
        fails(&ex(bad), Code::Syntax, "");
    }
    // Valid haus of another shape: rule-invalid.
    for other in [
        "T(1)",
        "[1, 2]",
        "{ a: 1 }",
        "x\"00ff\"",
        "1.5",
        "-2e3",
        "T(\"a\", \"b\")",
        "U(\"a\")",
        "T",
        "1_000",
        "0x1F",
        "0b101",
        "-2.5e-3",
        "0",
        "T(-0.5)",
    ] {
        fails(&ex(other), Code::Invalid, "not a value");
    }
}

#[test]
fn which_error_comes_first() {
    let deep = format!("pattern e = {}\"a\"{}", "(".repeat(129), ")".repeat(129));
    // The whole file is parsed first: a syntax error anywhere wins.
    fails(&format!("{deep}\nfn tag() = 1"), Code::Syntax, "reserved");
    // Then definitions in source order: an earlier ambiguity before a later nesting error.
    fails(&format!("pattern p0 = ({{x1: digit}} | \"0\")\n{deep}"), Code::Invalid, "ambiguous");
    fails(&format!("{deep}\npattern p0 = ({{x1: digit}} | \"0\")"), Code::TooLarge, "128");
    // Within one definition, the earlier step: a kind error (3) before 19 digits (4).
    fails(&clause("s is {x: digit*19 in 0..1}, s + 1 == 1"), Code::Invalid, "arithmetic");
    fails(&clause("s is {x: digit*19 in 0..1}, len(s) == 1"), Code::TooLarge, "18 digits");
    // Limits apply where a named pattern is defined, used or not.
    let caps = (0..33).map(|i| format!("{{c{i}: \"a\"}}")).collect::<Vec<_>>().join(" ");
    fails(&format!("pattern big = {caps}"), Code::TooLarge, "captures");
    // Counted as if used alone: its own marker counts when it has conditions.
    let caps32 = (0..32).map(|i| format!("{{c{i}: \"a\"}}")).collect::<Vec<_>>().join(" ");
    loads(&format!("pattern ok32 = {caps32}"));
    fails(&format!("pattern big = {caps32} where 1 == 1"), Code::TooLarge, "captures");
    fails("pattern n = {x: digit*19 in 0..1}", Code::TooLarge, "18 digits");
}

#[test]
fn unknown_names_inside_captures() {
    // Cross-fuzz 2: an unknown name inside an integer capture panicked; it is an unknown name.
    fails(&clause("s is {x2: dgit*1..3 in 661..774}"), Code::Invalid, "no pattern or character set dgit");
    fails(&clause("s is {x: (\"1\" dgit)? digit in 0..9}"), Code::Invalid, "no pattern or character set dgit");
    fails(&clause("s is {x: {y: dgit} in 0..9}"), Code::Invalid, "no pattern or character set dgit");
    fails(&clause("s is {x: dgit}"), Code::Invalid, "no pattern or character set dgit");
    fails(&clause("s is {x: digit in 0..nine()}"), Code::Invalid, "no function nine");
    fails("pattern p = {x: dgit in 0..9}", Code::Invalid, "no pattern or character set dgit");
    fails("pattern p = {x: digit in 0..9} where y == 1", Code::Invalid, "not defined");
    fails("pattern p = {x: digit in 0..9} where f(x)", Code::Invalid, "no function f");
}

#[test]
fn binder_parentheses_hold_a_sub() {
    fails(
        "type T0 = closed < T0 String > by \"t\" where T0(): \"a\" == \"a\" ok T0(\"a\") bad T0(\"b\")",
        Code::Syntax,
        "",
    );
}

#[test]
fn has_counts_no_nesting_level_and_len_one() {
    // 128 `not`s around `has(x)`: 128 levels, at the limit; 129 if `has` counted. It must load.
    let nots = |n: usize, inner: &str| format!("s is {{x: \"a\"}}?, {}{inner}", "not ".repeat(n));
    loads(&clause(&nots(128, "has(x)")));
    // `len(…)` counts one level with its argument: 128 `not`s around it are 129.
    loads(&clause(&nots(127, "len(s) == 1")));
    fails(&clause(&nots(128, "len(s) == 1")), Code::TooLarge, "128");
}

#[test]
fn arity_is_checked_in_step_3() {
    // `ident "(" [ expr ( "," expr )* ] ")"` parses with any number of arguments.
    fails(&clause("len() == 0"), Code::Invalid, "len takes 1 argument");
    fails(&clause("len(s, s) == 0"), Code::Invalid, "len takes 1 argument");
    fails(&clause("s is {x: \"a\"}?, has()"), Code::Invalid, "has takes 1 argument");
    fails(&clause("s is {x: \"a\"}?, has(x, x)"), Code::Invalid, "has takes 1 argument");
    fails(&clause("s is {x: \"a\"}?, has(1)"), Code::Invalid, "has takes a capture");
    let f = "fn f(a) = a + 1\n";
    fails(&format!("{f}{}", clause("f() == 1")), Code::Invalid, "f takes 1 arguments");
    fails(&format!("{f}{}", clause("f(1, 2) == 1")), Code::Invalid, "f takes 1 arguments");
    fails(&format!("fn g() = 1\n{}", clause("g(1) == 1")), Code::Invalid, "g takes 0 arguments");
}

#[test]
fn a_set_has_at_least_one_literal() {
    // Cross-fuzz 3: `"{" literal ( "," literal )* "}"`.
    fails(&clause("18 * 1 in {} otherwise \"m5\""), Code::Syntax, "");
    fails(&clause("len(s) in { 1, }"), Code::Syntax, "");
    loads(&clause("len(s) in { 1 }"));
}

#[test]
fn examples_take_trailing_commas_where_haus_does() {
    // Cross-fuzz 3: `payload ::= "(" value ( "," value )* [ "," ] ")"`, and arrays and records alike.
    let ex =
        |ok: &str| format!("type T0 = closed < T0 String > by \"t\" where T0(s): s is \"a\" ok {ok} bad T0(\"b\")");
    loads(&ex("T0(\"63\",)"));
    loads(&ex("T0(\"63\" , )"));
    // Valid haus of another shape: they parse, and are rule-invalid.
    for other in [
        "T0(\"a\", \"b\",)",
        "[1, 2,]",
        "[]",
        "{ a: 1, }",
        "{}",
        "T0(U(1,),)",
        "T0([1,],)",
        "T0({ a: [1,], },)",
        "T0 { a: 1, }",
    ] {
        fails(&ex(other), Code::Invalid, "not a value");
    }
    for bad in ["T0(,)", "T0(\"a\",,)", "[,]", "[1,,]", "{ , }", "{ a: 1,, }", "T0()"] {
        fails(&ex(bad), Code::Syntax, "");
    }
    // Attribute arguments, too.
    loads("type R = { @deprecated(\"use b\",) a: String }");
}

#[test]
fn reserved_words_are_no_names_in_expressions() {
    for e in ["len == 1", "has", "digit == 3", "s == alnum", "not tag", "len(s) == by"] {
        fails(&clause(e), Code::Syntax, "reserved");
    }
    loads(&clause("s is {x: \"a\"}?, has(x), len(s) == 1"));
}

// ── the Lean clean room's decided points ──────────────────────────

#[test]
fn a_literal_is_a_number_optionally_negated_without_parentheses() {
    fails(&clause("len(s) * (3) > 1"), Code::Invalid, "literal");
    fails(&clause("len(s) * -(3) > 1"), Code::Invalid, "literal");
    fails(&clause("len(s) div (2) > 1"), Code::Invalid, "literal");
    fails(&clause("len(s) mod (2) > 1"), Code::Invalid, "literal");
    fails(&clause("len(s) div -2 > 1"), Code::Invalid, "positive literal");
    loads(&clause("len(s) * -3 > -10, -3 * len(s) < 1, (len(s)) * 3 > 1, (len(s) + 1) div 2 > 0"));
}

#[test]
fn definition_names_cannot_name_captures_parameters_or_binders() {
    fails("pattern e5 = \"a\"\npattern e5q = {e5: \"x\"}", Code::Syntax, "e5 names a definition");
    fails("chars e3 = \"a\"\nfn f(e3) = e3 + 1", Code::Syntax, "e3 names a definition");
    // Against every definition in the file, also later ones.
    fails(&format!("{}\nfn s() = 1", clause("len(s) > 0")), Code::Syntax, "s names a definition");
    fails(&format!("{}\nchars x = \"a\"", clause("s is {x: \"a\"}")), Code::Syntax, "x names a definition");
    fails("pattern p = {q: \"a\"}\nfn q(a) = a", Code::Syntax, "q names a definition");
    // Before any rule-invalid of an earlier definition.
    fails("pattern amb = digit* digit*\npattern e5 = \"a\"\npattern e5q = {e5: \"x\"}", Code::Syntax, "e5");
    // Type names are another namespace.
    loads("type T = closed < T String >\npattern p = {t: \"a\"}");
}

#[test]
fn mod_and_len_intervals_are_never_narrowed() {
    // `x mod 1000` is 0..999 even for x in 0..9: 999 × 10^16 leaves 64 bits.
    fails(&clause("s is {x: digit in 0..9}, (x mod 1000) * 10000000000000000 >= 0"), Code::Invalid, "64 bits");
    loads(&clause("s is {x: digit in 0..9}, (x mod 100) * 10000000000000000 >= 0"));
    // `len` is 0..16 Mi even when the pattern bounds the text.
    fails(&clause("s is \"a\", len(s) * 1000000000000 > 0"), Code::Invalid, "64 bits");
}

#[test]
fn closed_variant_without_cases_and_types_defined_twice() {
    fails("type T = closed < > by \"t\" where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")", Code::Invalid, ""); // no case T (examples are checked first)
    fails("type T = closed < T String >\ntype T = closed < T String >", Code::Invalid, "defined twice");
    fails("pattern p = \"a\"\nfn p() = 1", Code::Invalid, "defined twice");
    fails("chars k = \"ab\"", Code::Invalid, "one character");
}

#[test]
fn has_and_defaults_on_a_present_capture_are_allowed() {
    loads(&clause("s is {x: digit in 0..9}, has(x), (x ?? 0) > 0"));
}

#[test]
fn named_pattern_markers_are_tags_for_ambiguity() {
    // Whether `e`'s conditions run depends on the reading.
    fails(&format!("pattern e = \"\" where 1 == 1\n{}", clause("s is (e | \"\")")), Code::Invalid, "ambiguous");
    loads(&format!("pattern e = \"\"\n{}", clause("s is (e | \"\")")));
}

#[test]
fn counts_expand_to_nested_options() {
    loads(&clause("s is \"a\"*0..2"));
    loads(&clause("s is \"a\"*1..3 \"b\""));
}

#[test]
fn pattern_nodes_by_the_table() {
    // ("" "") is a sequence (1) of two literals (1 each): 3; *255 is a sequence (1) of 255 copies: 766;
    // e*85 is 1 + 85 × 766 = 65,111, e*86 is 65,877.
    let e = "pattern e = (\"\" \"\")*255\n";
    loads(&format!("{e}pattern f = e*85"));
    fails(&format!("{e}pattern f = e*86"), Code::TooLarge, "expands");
}

#[test]
fn no_blank_is_needed_before_a_keyword() {
    loads(&clause("len(s) in 0..5otherwise \"m\""));
    loads(&clause("s is {x: digit*2in 10..99}otherwise \"m\""));
    loads("type T = closed < T String > by \"t\" where T(s): len(s) == 1ok T(\"a\") bad T(\"b\")");
    loads("type T = closed < T String > by \"t\" where T(s): len(s) >= 0bad T(\"a\") ok T(\"b\")");
}

#[test]
fn all_patterns_unambiguous_even_unused() {
    fails("pattern p = digit* digit*", Code::Invalid, "ambiguous");
}

/// `({c1: ""} | "") … ({c31: ""} | "") "a"`: 2^31 readings of the empty
/// prefix, two of which are already the ambiguity (§5.5); rejected at once
/// (an engine that keeps every reading takes exponential time).
#[test]
fn many_empty_readings_are_rejected_at_once() {
    let parts: Vec<String> = (1..=31).map(|i| format!("({{c{i}: \"\"}} | \"\")")).collect();
    let start = std::time::Instant::now();
    fails(&clause(&format!("s is {} \"a\"", parts.join(" "))), Code::Invalid, "ambiguous");
    assert!(start.elapsed() < std::time::Duration::from_secs(2), "{:?}", start.elapsed());
}
