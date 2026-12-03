//! The pattern engine: matching with captures, post-order checks, length
//! first, and the path-based ambiguity check with its witness.

mod common;

use common::{Code, Rules};

fn rule(conds: &str) -> Rules {
    let src = format!("type T = closed < T String > by \"t\" where T(s): {conds} ok T(\"a\") bad T(\"b\")");
    Rules::compile(&src).unwrap_or_else(|e| panic!("{e}\n{src}"))
}

fn ok(r: &Rules, t: &str) -> bool {
    r.check("T", t).is_ok()
}

/// The witness of an ambiguous pattern, from the error message.
fn witness(pattern: &str) -> String {
    let src = format!("type T = closed < T String > by \"t\" where T(s): s is {pattern} ok T(\"a\") bad T(\"b\")");
    let e = Rules::compile(&src).expect_err(pattern);
    assert_eq!(e.code, Code::Invalid, "{e}");
    let (_, rest) = e.message.split_once("ambiguous: ").unwrap_or_else(|| panic!("{e}"));
    let quoted = rest.strip_suffix(" has two readings").unwrap();
    quoted.trim_matches('"').to_string()
}

fn unambiguous(pattern: &str) {
    let src = format!("type T = closed < T String > by \"t\" where T(s): s is {pattern} ok T(\"a\") bad T(\"b\")");
    if let Err(e) = Rules::compile(&src) {
        panic!("{pattern} should be unambiguous: {e}");
    }
}

#[test]
fn literals_classes_ranges() {
    let r = rule("s is \"ab\"*2 (digit | upper | lower)? \"é\"..\"ü\"");
    assert!(ok(&r, "ababö"));
    assert!(ok(&r, "abab7é"));
    assert!(!ok(&r, "ababÿ"));
    assert!(!ok(&r, "abö"));
    assert!(!ok(&r, "ababö "));
    assert!(!ok(&r, ""));
    let e = rule("s is \"\"");
    assert!(ok(&e, ""));
    assert!(!ok(&e, "a"));
}

#[test]
fn counts() {
    let r = rule("s is \"a\"*2..4 \"b\"*1.. \"c\"*0..1 \"d\"*");
    for t in ["aab", "aaaabbbcddd", "aaabcd", "aabd"] {
        assert!(ok(&r, t), "{t}");
    }
    for t in ["ab", "aaaaab", "aa", "aabcc"] {
        assert!(!ok(&r, t), "{t}");
    }
    let zero = rule("s is \"a\"*0 \"b\"");
    assert!(ok(&zero, "b"));
}

#[test]
fn integer_and_text_captures() {
    let r = rule(
        "s is {a: digit*1..3 in 0..999} \"-\" {b: digit*1..3 in 0..999} {c: alpha*1..}?, a < b, (c ?? \"x\") != \"no\"",
    );
    assert!(ok(&r, "12-13"));
    assert!(ok(&r, "012-13"));
    assert!(!ok(&r, "13-12"));
    assert!(ok(&r, "1-2abc"));
    assert!(!ok(&r, "1-2no"));
    assert!(ok(&r, "1-2"));
}

#[test]
fn has_and_defaults() {
    let r = rule(
        "s is ({x: digit in 0..9} | {y: alpha}) {z: \"!\"}?, has(x) or (y ?? \"\") == \"q\", (x ?? 5) != 7, not has(z)",
    );
    assert!(ok(&r, "3"));
    assert!(ok(&r, "q"));
    assert!(!ok(&r, "r"));
    assert!(!ok(&r, "7"));
    assert!(!ok(&r, "3!"));
}

#[test]
fn ranges_after_matching() {
    let r = rule("s is {h: digit*2 in 0..23} (\":\" {m: digit*2 in 0..59})?");
    assert!(ok(&r, "23"));
    assert!(ok(&r, "23:59"));
    assert!(!ok(&r, "24"));
    assert!(!ok(&r, "23:60"));
}

#[test]
fn named_patterns_carry_their_conditions() {
    let src = r#"
        pattern even = {d: digit in 0..9} where d mod 2 == 0   otherwise "odd"
        pattern pair = even "," even
        type T = closed < T String > by "t" where T(s): s is pair | "x" even?   otherwise "outer" ok T("x") bad T("y")
    "#;
    let r = Rules::compile(src).unwrap();
    assert!(r.check("T", "2,4").is_ok());
    assert_eq!(r.check("T", "2,5").unwrap_err().message, "odd");
    assert_eq!(r.check("T", "3,4").unwrap_err().message, "odd");
    assert!(r.check("T", "x").is_ok());
    assert!(r.check("T", "x8").is_ok());
    assert_eq!(r.check("T", "x9").unwrap_err().message, "odd");
    assert_eq!(r.check("T", "y").unwrap_err().message, "outer");
}

#[test]
fn post_order_innermost_first() {
    // The inner pattern's condition is checked before the outer one's.
    let src = r#"
        pattern inner = {a: digit in 0..9} where a != 1   otherwise "inner"
        pattern outer = {b: inner digit} where b != "12" and b != "13"  otherwise "outer"
        type T = closed < T String > by "t" where T(s): s is outer, len(s) == 3  otherwise "clause" ok T("x") bad T("y")
    "#;
    let r = Rules::compile(src).unwrap();
    assert_eq!(r.check("T", "12").unwrap_err().message, "inner");
    assert_eq!(r.check("T", "22").unwrap_err().message, "clause");
    let src2 = src.replace("a != 1", "a != 9");
    let r2 = Rules::compile(&src2).unwrap();
    assert_eq!(r2.check("T", "12").unwrap_err().message, "outer");
}

#[test]
fn fixed_texts_without_otherwise() {
    // Without any `otherwise`: the draft's fixed texts.
    let src = r#"
        pattern even = {d: digit in 0..9} where d mod 2 == 0
        type T = closed < T String > by "t"
          where T(s): s is {n: digit*2 in 10..20} "-" even, len(s) <= 4
          ok T("12-4") bad T("x")
    "#;
    let r = Rules::compile(src).unwrap();
    let msg = |t: &str| r.check("T", t).unwrap_err().message;
    assert_eq!(msg("x"), "does not match");
    assert_eq!(msg("99-4"), "a capture is out of its range");
    assert_eq!(msg("12-5"), "a condition does not hold"); // the named pattern's condition
    assert_eq!(msg("12-4-"), "longer than 4 characters");
    let r = rule("len(s) > 1");
    assert_eq!(r.check("T", "a").unwrap_err().message, "a condition does not hold");
    // With the `is` condition's message: it stands for the match, ranges and conditions without their own.
    let with_is = src.replace("\"-\" even,", "\"-\" even otherwise \"is\",");
    let r = Rules::compile(&with_is).unwrap();
    let msg = |t: &str| r.check("T", t).unwrap_err().message;
    assert_eq!(msg("x"), "is");
    assert_eq!(msg("99-4"), "is");
    assert_eq!(msg("12-5"), "is");
    // A named pattern's own message wins over the `is` condition's.
    let own = with_is.replace("d mod 2 == 0", "d mod 2 == 0 otherwise \"odd\"");
    assert_eq!(Rules::compile(&own).unwrap().check("T", "12-5").unwrap_err().message, "odd");
}

#[test]
fn first_failing_condition_in_source_order() {
    let r = rule("len(s) > 3 otherwise \"short\", s is digit* otherwise \"digits\", len(s) < 6 otherwise \"long\"");
    assert_eq!(r.check("T", "ab").unwrap_err().message, "short");
    assert_eq!(r.check("T", "abcd").unwrap_err().message, "digits");
    assert_eq!(r.check("T", "1234567").unwrap_err().message, "long");
    assert!(ok(&r, "1234"));
}

#[test]
fn length_first_bounds_are_exact_and_the_smallest_wins() {
    // `p*0` accepts only the empty text, whatever `p` is: N is 0, not the `len` condition's 3.
    let r = rule("s is {x0: (\"a\"..\"c\"* | \"ab\"?)*0} otherwise \"m0\", len(x0) <= 3 otherwise \"m1\"");
    assert!(ok(&r, ""));
    assert_eq!(r.check("T", "a").unwrap_err().message, "longer than 0 characters");
    // A `len` bound holds whatever the capture contains, stars included.
    let r = rule("s is {n: (upper \"A\")* \"b\"}, len(n) <= 1 otherwise \"m1\", len(n) <= 3 otherwise \"m2\"");
    assert_eq!(r.check("T", "AAb").unwrap_err().message, "longer than 1 characters");
    // Only the literal form counts: `len(n) < 4` gives no bound, so the condition's message.
    let r = rule("s is {n: alpha*}, len(n) < 4 otherwise \"m1\"");
    assert_eq!(r.check("T", "abcde").unwrap_err().message, "m1");
}

#[test]
fn length_first_only_from_the_bare_whole_condition() {
    // Not in parentheses, not inside `and`, not `n >= len(c)`: then the condition's own message.
    for cond in ["(len(c) <= 3)", "len(c) <= 3 and len(c) >= 0", "3 >= len(c)", "len((c)) <= 3", "len(c) <= (3)"] {
        let r = rule(&format!("s is {{c: alpha*}}, {cond} otherwise \"m\""));
        assert_eq!(r.check("T", "abcd").unwrap_err().message, "m", "{cond}");
    }
    let r = rule("s is {c: alpha*}, len(c) <= 3 otherwise \"m\"");
    assert_eq!(r.check("T", "abcd").unwrap_err().message, "longer than 3 characters");
}

#[test]
fn length_first() {
    let r = rule("s is digit*1..4 otherwise \"form\"");
    let huge = "1".repeat(16 * 1024 * 1024);
    let t = std::time::Instant::now();
    assert_eq!(r.check("T", &huge).unwrap_err().message, "longer than 4 characters");
    assert!(t.elapsed().as_millis() < 50, "{:?}", t.elapsed());
    // From a `len` condition on a capture that spans the whole text.
    let r = rule("s is {n: alpha*}, len(n) <= 3 otherwise \"long\"");
    let t = std::time::Instant::now();
    assert_eq!(r.check("T", &"a".repeat(16 * 1024 * 1024)).unwrap_err().message, "longer than 3 characters");
    assert!(t.elapsed().as_millis() < 50, "{:?}", t.elapsed());
    assert!(ok(&r, "abc"));
}

#[test]
fn ambiguous_patterns_with_witnesses() {
    assert_eq!(witness("digit* digit*"), "0");
    assert_eq!(witness("\"a\" | \"a\""), "a");
    assert_eq!(witness("{x: \"a\"} (\"b\" | \"b\")"), "ab");
    assert_eq!(witness("{x: \"\"} | \"\""), "");
    assert_eq!(witness("({a: \"\"} | {b: \"\"}) \"x\""), "x");
    assert_eq!(witness("\"x\" ({a: \"\"} | {b: \"\"})"), "x");
    assert_eq!(witness("{c: alpha*}?"), "");
    assert_eq!(witness("\"a\"? \"a\"?"), "a");
    assert_eq!(witness("(alpha | lower)*"), "a");
    assert_eq!(witness("digit*1..3 digit*1..3"), "000");
    assert_eq!(witness("\"x\" ({a: \"\"} | {b: \"\"}) \"y\""), "xy");
    assert_eq!(witness("\"x\"* (\"x\" \"y\" | \"y\")? \"y\"*"), "y");
    assert_eq!(witness("(\"ab\" | \"a\") (\"bc\" | \"c\")"), "abc");
    assert_eq!(witness("{x: \"a\"}? \"a\"*"), "a");
    assert_eq!(witness("\"a\"*2..3 \"a\"*0..1"), "aaa");
    // Ambiguity in a named pattern is found where it is defined.
    let e = Rules::compile("pattern p = (digit | \"0\"..\"5\")").unwrap_err();
    assert!(e.message.contains("\"0\" has two readings"), "{e}");
}

#[test]
fn unambiguous_patterns() {
    unambiguous("digit* digit");
    unambiguous("alpha* lower");
    unambiguous("(\"a\" \"b\"?)*");
    unambiguous("\"x\"* \"y\"");
    unambiguous("{x: \"a\"}? \"b\"");
    unambiguous("(\"a\" | \"b\")* \"a\" (\"a\" | \"b\")*3");
    unambiguous("\"0\"* \"1\"..\"9\" digit*");
    unambiguous("(\"a\"?)*");
    // Two ways between the same positions with the same tags are one edge (draft, step 6).
    unambiguous("(\"\" | \"\") \"a\"");
    unambiguous("\"\" | \"\"");
    unambiguous("\"a\" (\"\" | \"\")");
    unambiguous("(\"\" | \"\")*");
    assert_eq!(witness("(\"a\"?)*0..2"), "a"); // two positions for one "a", not empty readings
    unambiguous("(\"a\"*)*");
}

#[test]
fn std_time_patterns_are_unambiguous() {
    // Compiling time.rules checks every pattern, Duration and zone included.
    Rules::compile(include_str!("../../../test-suite/rules/schemas/std-time.schema.haus")).unwrap();
}

// A type with several cases: the value TYPE(text) is the case named like the
// type, checked with that case's clause; the other cases need no rule.

fn compile(src: &str) -> Rules {
    Rules::compile(src).unwrap_or_else(|e| panic!("{e}\n{src}"))
}

#[test]
fn the_case_named_like_the_type_is_checked() {
    for shape in [
        "closed < T0 String | Other (Maybe String) >",
        "closed < Other (Maybe String) | T0 String >",
        "closed < A Int | T0 String | B { x: String } >",
        "< T0 String | Other >",
    ] {
        let src =
            format!("type T0 = {shape} by \"g\" where T0(s): s is \"b\" otherwise \"is\" ok T0(\"b\") bad T0(\"bad\")");
        let r = compile(&src);
        assert!(r.check("T0", "b").is_ok(), "{shape}");
        assert_eq!(r.check("T0", "x").unwrap_err().message, "is", "{shape}");
        assert_eq!(r.check("T0", "xx").unwrap_err().message, "longer than 1 characters", "{shape}");
    }
}

#[test]
fn clauses_on_two_cases_check_the_right_one() {
    let src = r#"
        type T0 = closed < Other String | T0 String >
          by "g"
          where Other(o): o is digit*  otherwise "other"
          where T0(s): s is alpha*     otherwise "t0"
          ok T0("ab") bad T0("12")
    "#;
    let r = compile(src);
    assert!(r.check("T0", "ab").is_ok());
    assert_eq!(r.check("T0", "12").unwrap_err().message, "t0");
}

#[test]
fn a_type_without_a_case_of_its_name() {
    let r = compile(
        "type T0 = closed < A String | B String > by \"g\" where A(s): s is \"a\" ok A(\"a\") bad A(\"b\")\n\
         type R = { a: String }\ntype P = closed < P String >",
    );
    // Appendix A: only a name that isn't a type of the file is "not a type"; the
    // rule is checked, not the value's shape, so a type without a clause for
    // the case, or without a rule, accepts the value.
    assert!(r.check("T0", "a").is_ok());
    assert!(r.check("R", "a").is_ok());
    assert!(r.check("P", "anything").is_ok()); // no rule: shape only
    assert_eq!(r.check("Q", "a").unwrap_err().message, "not a type of these rules");
}
