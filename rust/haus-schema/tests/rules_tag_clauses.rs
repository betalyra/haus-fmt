//! Tag clauses (spec/rules.md §4.3, §7.4, §9) and imports (§3).

mod common;

use common::{Code, Error, Rules};

fn compile(src: &str) -> Result<Rules, Error> {
    Rules::compile(src)
}

fn loads(src: &str) -> Rules {
    compile(src).unwrap_or_else(|e| panic!("should load: {e}\n{src}"))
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

/// A probe file: `defs`, then `type C = < >` with the tag clause `where tag is TAG`, then a plain `T`.
fn probe(defs: &str, tag: &str) -> String {
    format!(
        "{defs}
type C = < >
  by \"g\"
  where tag is {tag}
  ok Aa
  bad A
type T = closed < T String >
  by \"g\"
  where T(s): s is \"a\"
  ok T(\"a\")
  bad T(\"b\")
"
    )
}

/// The tag clause of `C` accepts `Aa` and rejects `A` and `AA`.
fn checks_aa(r: &Rules) {
    assert!(r.check_tag("C", "Aa").is_ok());
    assert!(r.check_tag("C", "A").is_err());
    assert!(r.check_tag("C", "AA").is_err());
}

#[test]
fn probe_tag_clause_without_definitions() {
    // Rejected before: the spike refused every tag clause, and a rule needed a case clause.
    checks_aa(&loads(&probe("", "upper lower")));
}

#[test]
fn probe_named_pattern_in_a_tag_clause() {
    checks_aa(&loads(&probe("pattern q0 = lower", "upper q0")));
}

#[test]
fn probe_named_pattern_with_captures_in_a_tag_clause() {
    checks_aa(&loads(&probe("pattern q1 = {x: lower}", "upper q1")));
}

#[test]
fn probe_named_pattern_with_conditions_in_a_tag_clause() {
    checks_aa(&loads(&probe("pattern q2 = lower where 1 == 1", "upper q2")));
}

#[test]
fn probe_unused_named_pattern() {
    checks_aa(&loads(&probe("pattern q0 = lower", "upper lower")));
}

#[test]
fn probe_import_after_a_named_pattern() {
    fails(&probe("pattern p = \"a\"\nimport std/time (Date)", "upper lower"), Code::Syntax, "the imports come first");
}

#[test]
fn probe_import_is_not_a_name() {
    fails(&probe("pattern import = \"a\"", "upper lower"), Code::Syntax, "reserved");
}

#[test]
fn a_tag_clause_alone_is_a_rule() {
    let r = loads("type Currency = < > by \"ISO 4217\" where tag is upper*3 ok EUR bad Eur");
    assert!(r.check_tag("Currency", "EUR").is_ok());
    assert_eq!(r.check_tag("Currency", "Eur").unwrap_err().message, "does not match");
    // A value with a payload is rejected by the tag clause.
    assert_eq!(r.check("Currency", "x").unwrap_err().message, "does not match");
    fails("type C = < > by \"g\" ok EUR bad Eur", Code::Invalid, "no clause");
}

#[test]
fn place_of_tag_clauses() {
    fails(
        "type C = < > by \"g\" where tag is upper where tag is lower ok A bad B",
        Code::Invalid,
        "a second tag clause",
    );
    fails("type C a = < > by \"g\" where tag is upper ok A bad B", Code::Invalid, "parameters");
    fails("type C = (< >) by \"g\" where tag is upper ok A bad B", Code::Invalid, "variant");
    // Beside case clauses, on an open or a closed variant.
    let r = loads(
        "type T = closed < T String | A | B > by \"g\" where tag is \"A\" | \"B\" where A: 1 > 0 ok A bad T(\"a\")",
    );
    assert!(r.check_tag("T", "A").is_ok());
    assert!(r.check_tag("T", "T").is_err());
    assert!(r.check("T", "a").is_err(), "T(\"a\") has a payload");
}

#[test]
fn a_tag_pattern_accepts_only_tags() {
    for tag in ["lower", "upper?", "\"\"", "upper \"-\"", "alpha", "upper \"é\"", "\"A\" | \"b\"", "upper*"] {
        fails(&probe("", tag), Code::Invalid, "not a tag");
    }
    for tag in ["upper", "upper (alnum | \"_\")*", "\"A\"..\"Z\" digit*2", "\"X\" | \"Y_1\""] {
        loads(&probe("", tag).replace("ok Aa", "ok X").replace("bad A\n", "bad X1\n"));
    }
    // Through a character set and a named pattern.
    fails(&probe("chars c = upper | \"-\"", "upper c"), Code::Invalid, "not a tag");
    loads(&probe("chars c = lower | \"_\"", "upper c"));
    fails(&probe("pattern q = \"a\"?", "q"), Code::Invalid, "not a tag");
}

#[test]
fn a_tag_pattern_is_unambiguous() {
    fails(&probe("", "upper (lower | \"a\")"), Code::Invalid, "ambiguous");
    // Ambiguity (step 5) comes before the tag check, both rule-invalid.
    fails(&probe("", "(\"a\" | \"a\")"), Code::Invalid, "ambiguous");
}

#[test]
fn examples_of_an_open_variant_take_any_tag() {
    loads("type C = < A String > by \"g\" where tag is upper ok B(1, \"x\") bad Ba");
    fails("type C = < A String > by \"g\" where tag is upper ok A(1) bad B", Code::Invalid, "not a value");
    fails("type C = closed < A > by \"g\" where tag is upper ok A bad B", Code::Invalid, "not a value");
}

#[test]
fn tag_clause_scope_and_size() {
    fails(&probe("", "upper q"), Code::Invalid, "no pattern or character set q");
    fails(&probe("", "upper {x: lower}*"), Code::Invalid, "inside a repetition");
    fails(&probe("", "{x: upper \"a\"*2888}"), Code::SchemaTooLarge, "the load cost");
    // A capture's range is checked when the schema loads, too.
    fails(&probe("", "upper {d: digit in 2..1}"), Code::Invalid, "empty");
}

/// The operations of a tag clause count toward the type's rule, with those
/// of its longest case clause (rules.md §7.4).
#[test]
fn tag_clause_operations() {
    // The match, and for each use of q its capture, the range, the use and a comparison.
    let q = "pattern q = {d: digit in 0..9} where d != 5";
    let file = |uses: usize, tag: &str| {
        probe(q, &format!("upper {tag}{}", " q".repeat(uses))).replace("ok Aa", &format!("ok A{}", "1".repeat(uses)))
    };
    loads(&file(7, "{a: \"\"} {b: \"\"} {c: \"\"}"));
    let more = "{a: \"\"} {b: \"\"} {c: \"\"} {e: \"\"}";
    fails(&file(7, more), Code::TooLarge, "a tag clause takes more than 32 operations");
    // Each clause by itself: beside this one, a case clause has all of its own 96.
    let both = |terms: usize| {
        format!(
            "type T = < T | U > by \"t\" where tag is upper {{x: \"\"}} \
             where T: 0{} > 0 ok U bad T",
            " + 1".repeat(terms)
        )
    };
    loads(&both(95));
    fails(&both(96), Code::TooLarge, "a case clause takes more than 96 operations");
}

#[test]
fn checking_a_tag_is_an_is_without_length_first() {
    let r = loads(
        "pattern n = {d: digit in 1..5} where d != 3 otherwise \"three\"
         pattern m = {d: digit in 1..5} where d != 4
         type C = < >
           by \"g\"
           where tag is upper (n | \"X\" m | \"Y\" {k: digit in 2..3})? otherwise \"tag\"
           ok A bad Aa
         type D = < >
           by \"g\"
           where tag is upper (n | \"X\" m | \"Y\" {k: digit in 2..3})?
           ok A bad Aa
         type E = < > by \"g\" where tag is upper*3 ok EUR bad E",
    );
    let message = |ty: &str, tag: &str| r.check_tag(ty, tag).err().map(|e| e.message);
    for ty in ["C", "D"] {
        for tag in ["A", "A1", "AX5", "AY2"] {
            assert_eq!(message(ty, tag), None, "{ty} {tag}");
        }
    }
    // The pattern, then capture ranges and named patterns' conditions, with the
    // clause's `otherwise` standing for the `is` condition's (§9.3).
    for (tag, c, d) in [
        ("a", "tag", "does not match"),
        ("A9", "tag", "a capture is out of its range"),
        ("AY1", "tag", "a capture is out of its range"),
        ("A3", "three", "three"),
        ("AX4", "tag", "a condition does not hold"),
    ] {
        assert_eq!(message("C", tag).as_deref(), Some(c), "C {tag}");
        assert_eq!(message("D", tag).as_deref(), Some(d), "D {tag}");
    }
    // No length first: a longer tag doesn't match, whatever the pattern's bound.
    assert_eq!(message("E", "EURO").as_deref(), Some("does not match"));
    assert_eq!(message("E", &"E".repeat(1000)).as_deref(), Some("does not match"));
    // A type without a tag clause accepts every tag; an unknown type is no type.
    let plain = loads("type T = closed < T String > by \"t\" where T(s): s is \"a\" ok T(\"a\") bad T(\"b\")");
    assert!(plain.check_tag("T", "anything").is_ok());
    assert_eq!(plain.check_tag("U", "A").unwrap_err().message, "not a type of these rules");
}

#[test]
fn a_value_with_a_payload_is_rejected_by_the_tag_clause() {
    let rule =
        |tag: &str, case: &str| format!("type T = closed < T String | U > by \"t\" {tag} {case} ok U bad T(\"b\")");
    let tag = "where tag is upper otherwise \"no payload\"";
    // A clause for the case could never be reached (§4.3), in either order.
    let case = "where T(s): s is \"a\"";
    fails(&rule(tag, case), Code::Invalid, "never reached");
    fails(&rule(case, tag), Code::Invalid, "never reached");
    let r = loads(&rule(tag, "where U: 1 > 0"));
    assert_eq!(r.check("T", "a").unwrap_err().message, "no payload");
    assert_eq!(r.check("T", "b").unwrap_err().message, "no payload");
}

#[test]
fn a_type_without_the_case_accepts_the_value() {
    // The runner checks the rule only, not the value's shape (Appendix A).
    let r = loads("type T = closed < A String > by \"t\" where A(s): s is \"a\" ok A(\"a\") bad A(\"b\")");
    assert!(r.check("T", "x").is_ok());
    let none = loads("type T = { a: String }");
    assert!(none.check("T", "x").is_ok());
}

#[test]
fn imports() {
    for import in [
        "import std/time (Date)",
        "import std/time (Date, Instant,)",
        "import @haus-fmt/money (Money)",
        "import @haus-fmt/money@1 ( Money )",
        "import ./common (A)",
        "import ../../shared/common-1.x (A)",
        "import /* a comment */ std/time // another\n (Date)",
    ] {
        loads(&format!("{import}\n{}", probe("", "upper lower")));
    }
    for import in [
        "import std/ (Date)",
        "import std/time ()",
        "import std/time Date",
        "import ./a/../b (A)",
        "import ./a/ (A)",
        "import ./a//b (A)",
        "import ./ (A)",
        "import . (A)",
        "import foo (A)",
        "import (A)",
    ] {
        fails(&format!("{import}\n{}", probe("", "upper lower")), Code::Syntax, "");
    }
    // `import` ends a pattern, a named pattern's conditions, and a clause's: an error there, as imports come first.
    let late =
        format!("pattern p = {{x: \"a\"}} where x == \"a\",\nimport std/time (Date)\n{}", probe("", "upper lower"));
    fails(&late, Code::Syntax, "the imports come first");
    fails(&probe("", "upper import"), Code::Syntax, "");
    fails("type T = closed < T String > by \"t\" where T(import): 1 == 1 ok T(\"a\") bad T(\"b\")", Code::Syntax, "");
    fails("fn f(import) = 1", Code::Syntax, "reserved");
    fails("chars import = \"a\"", Code::Syntax, "reserved");
    fails("type T import = < >", Code::Syntax, "reserved");
    // A record key may be `import`.
    loads("type R = { import: String, other: < A > }");
}

#[test]
fn a_character_set_item_is_a_pname() {
    fails("chars c = if", Code::Syntax, "reserved");
    fails("chars c = import", Code::Syntax, "reserved");
    fails("chars c = \"a\" | _", Code::Syntax, "reserved");
    fails("chars c = d", Code::Invalid, "no character set d");
    loads("chars d = digit\nchars c = d | upper");
}

#[test]
fn attributes_end_conditions() {
    loads(&format!(
        "pattern p = {{x: \"a\"}} where x == \"a\",\n@deprecated(\"old\") {}",
        probe("", "upper lower").trim_start()
    ));
}
