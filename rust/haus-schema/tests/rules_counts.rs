//! What a rule costs for one value and for one character (spec/rules.md
//! §7.4, §7.5), as the compile report gives it, on both sides of each limit.

use haus::ErrorCode as Code;
use haus_schema::Schema;

fn loaded(text: &str) -> Schema {
    Schema::parse(text).unwrap_or_else(|e| panic!("{e}\n{text}"))
}

fn error(text: &str) -> (Option<Code>, Option<(usize, usize)>) {
    let e = Schema::parse(text).expect_err(text);
    (e.code(), e.position())
}

/// The operations of `T`'s rule, and the steps for each character of its arguments.
fn counts(text: &str) -> (u64, Vec<u64>) {
    let report = loaded(text).report();
    let last = |line: &String| line.rsplit(' ').next().unwrap().parse().unwrap();
    let operations = report.iter().find(|l| l.starts_with("type ./schema#T ")).map(last).unwrap();
    (operations, report.iter().filter(|l| l.starts_with("argument ./schema#T ")).map(last).collect())
}

/// `T` with one argument of the type `ty`, whose rule has the condition `cond`.
fn rule(ty: &str, cond: &str) -> String {
    let example = match ty {
        "String" => "\"a\"",
        "Bytes" => "x\"\"",
        _ if ty.starts_with("Array") => "[]",
        _ => "1",
    };
    format!("type T = closed < T ({ty}) >\n  by \"t\"\n  where T(a): {cond}\n  ok T({example})\n  bad T({example})")
}

fn set(k: usize, element: impl Fn(usize) -> String) -> String {
    format!("{{ {} }}", (0..k).map(element).collect::<Vec<_>>().join(", "))
}

#[test]
fn a_set_counts_its_logarithm() {
    for (k, n) in [(1, 1), (2, 2), (3, 3), (4, 3), (5, 4), (180, 9), (4000, 13)] {
        let numbers = format!("a in {}", set(k, |i| i.to_string()));
        for ty in ["Int", "UInt64", "Decimal"] {
            assert_eq!(counts(&rule(ty, &numbers)), (n, vec![n]), "{ty}, {k}");
        }
        // An integer of a fixed size and a float have no characters to read;
        // a float is tested for NaN.
        assert_eq!(counts(&rule("Int32", &numbers)), (n, vec![]), "{k}");
        assert_eq!(counts(&rule("Float64", &numbers)), (n + 1, vec![]), "{k}");
        let texts = set(k, |i| format!("\"{i}\""));
        assert_eq!(counts(&rule("String", &format!("a in {texts}"))), (n, vec![n]), "{k}");
        // A capture's characters are the argument's: the `is`, the capture and the set.
        let capture = rule("String", &format!("a is {{c: digit*}}, c in {texts}"));
        assert_eq!(counts(&capture), (n + 2, vec![n + 2]), "{k}");
    }
    // As it is written, equal elements included; a range is one operation.
    assert_eq!(counts(&rule("Int", "a in { 1, 1, 1 }")), (3, vec![3]));
    assert_eq!(counts(&rule("Int", "a in 1..3")), (1, vec![1]));
    assert_eq!(counts(&rule("UInt64", "a in 1..3, a != 2, a == a")), (3, vec![]));
    // The same set of the same value is one operation, also when its numbers are written in another way.
    assert_eq!(counts(&rule("Decimal", "a in { 1, 2 }, a in { 1.0, 2.00 }")), (2, vec![2]));
    // Six sets of 4,000 elements, and a seventh.
    let sets = |n: usize| (0..n).map(|i| format!("a + {i} in {}", set(4000, |x| x.to_string()))).collect::<Vec<_>>();
    assert_eq!(counts(&rule("Int8", &sets(6).join(", "))), (84, vec![]));
    assert_eq!(error(&rule("Int8", &sets(7).join(", "))).0, Some(Code::RuleTooLarge));
}

#[test]
fn the_length_of_a_text_reads_it_once() {
    assert_eq!(counts(&rule("String", "len(a) > 0")), (2, vec![1]));
    assert_eq!(counts(&rule("String", "len(a) > 0, len(a) < 9, len(a) + 1 > len(a)")), (5, vec![1]));
    // Through a function, the same length.
    let through = format!("fn size(x) = len(x)\n{}", rule("String", "size(a) > 0, len(a) < 9"));
    assert_eq!(counts(&through), (3, vec![1]));
    // Of a capture, of bytes and of a collection it is known.
    assert_eq!(counts(&rule("String", "a is {c: \"\"}, len(c) == 0")), (4, vec![2]));
    assert_eq!(counts(&rule("Bytes", "len(a) == 0")), (2, vec![]));
    assert_eq!(counts(&rule("Array Int", "len(a) == 0")), (2, vec![]));
    // 64 steps of an `is`, and the length.
    let long =
        |more: &str| format!("chars c = \"a\" | \"b\"\n{}", rule("String", &format!("a is c* \"a\" c*30{more}")));
    assert_eq!(counts(&long("")), (1, vec![64]));
    assert_eq!(error(&long(", len(a) > 0")), (Some(Code::RuleTooLarge), Some((4, 3))));
}

#[test]
fn an_argument_that_no_result_needs_is_no_operation() {
    let functions = "fn f0(p) = 10\nfn f1(p) = f0(p)\n";
    assert_eq!(counts(&format!("{functions}{}", rule("String", "f1(len(a) + 1) == 10"))), (1, vec![]));
    // It is checked all the same.
    let wide = "f1(len(a) * 9000000000000) == 10";
    assert_eq!(error(&format!("{functions}{}", rule("String", wide))).0, Some(Code::RuleInvalid));
}

/// Each clause has a limit of its own, at its place; the report gives the most.
#[test]
fn each_clause_is_counted_by_itself() {
    let clauses = |tag: usize, first: usize, second: usize| {
        let sum = |x: &str, n: usize| format!("{x}{} > 0", " + 1".repeat(n - 1));
        let captures: String = (1..tag).map(|i| format!(" {{c{i}: \"\"}}")).collect();
        format!(
            "type T = < A Int8 | B Int8 | C >\n  by \"t\"\n  where tag is upper{captures}\n  where A(n): {}\n  \
             where B(n): {}\n  ok A(1)\n  bad A(-1)",
            sum("n", first),
            sum("n", second)
        )
    };
    assert_eq!(counts(&clauses(32, 96, 96)), (96, vec![2]));
    assert_eq!(counts(&clauses(32, 3, 4)).0, 32);
    assert_eq!(error(&clauses(33, 96, 96)), (Some(Code::RuleTooLarge), Some((3, 3))));
    assert_eq!(error(&clauses(32, 97, 96)), (Some(Code::RuleTooLarge), Some((4, 3))));
    assert_eq!(error(&clauses(32, 96, 97)), (Some(Code::RuleTooLarge), Some((5, 3))));
}

/// A clause of a case without a payload is worked out when it is loaded.
#[test]
fn a_clause_that_reads_nothing_holds_or_not() {
    let schema = loaded(
        "type T = < None | Some Int8 >\n  by \"t\"\n  where tag is upper alpha*\n  where None: 1 < 2, 3 in { 4 } otherwise \"never\"\n  \
         ok Some(1)\n  bad None",
    );
    let decode = |text: &str| schema.decode("T", &haus::parse_one(text).unwrap()).map_err(|e| e.message);
    assert_eq!(decode("None").unwrap_err(), "never");
    assert!(decode("Other").is_ok());
}

/// The steps that several rules take together are summed when every
/// definition is checked (§8.1), wherever they are, at the clause that goes over.
#[test]
fn the_sums_through_nested_binders_come_last() {
    let reads = |n: usize| vec!["s is \"a\""; n].join(", ");
    let of = |inner: usize, outer: usize, more: &str| {
        format!(
            "type Outer = closed < O Inner Int8 >\n  by \"o\"\n  where O(I(s), n):\n    n > 0,\n    {}\n  ok O(I(\"a\"), 1)\n  bad O(I(\"b\"), 1)\n\
             type Inner = closed < I String >\n  by \"i\"\n  where I(s): {}\n  ok I(\"a\")\n  bad I(\"b\")\n{more}",
            reads(outer),
            reads(inner)
        )
    };
    loaded(&of(16, 16, ""));
    assert_eq!(error(&of(16, 17, "")), (Some(Code::RuleTooLarge), Some((3, 3))));
    // Any error of a definition is reported first.
    assert_eq!(error(&of(16, 17, "chars c = \"ab\"")), (Some(Code::RuleInvalid), Some((13, 1))));
    assert_eq!(error(&of(16, 17, "fn f(x) = x")), (Some(Code::RuleInvalid), Some((13, 1))));
    // A clause that is over by itself is an error of its definition.
    assert_eq!(error(&of(33, 17, "chars c = \"ab\"")), (Some(Code::RuleTooLarge), Some((10, 3))));
}

/// The whole message says whose clause takes how much, and the limit.
#[test]
fn the_messages_name_the_clause_and_the_limit() {
    let message = |text: &str| Schema::parse(text).expect_err(text).to_string();
    let sum = format!("len(a){} > 0", " + 1".repeat(95));
    let operations = "the clause of T takes more than 96 operations for one value (rules.md §7.4)";
    assert_eq!(message(&rule("String", &sum)), format!("3:3: {operations}"));

    let tag = |pattern: &str| {
        format!("chars c = \"A\" | \"B\"\ntype T = < A | B >\n  by \"t\"\n  where tag is {pattern}\n  ok A\n  bad B")
    };
    let captures: String = (1..=32).map(|i| format!(" {{c{i}: \"A\"}}")).collect();
    let operations = "the tag clause of T takes more than 32 operations for one value (rules.md §7.4)";
    assert_eq!(message(&tag(&captures)), format!("4:3: {operations}"));
    let steps = "the tag clause of T takes 66 steps for each character of the tag, at most 64 (rules.md §7.5)";
    assert_eq!(message(&tag("c* \"A\" c*31")), format!("4:3: {steps}"));

    let long = format!("chars c = \"a\" | \"b\"\n{}", rule("String", "a is c* \"a\" c*31"));
    let steps = "the clause of T takes 66 steps for each character of an argument, at most 64 (rules.md §7.5)";
    assert_eq!(message(&long), format!("4:3: {steps}"));

    let reads = |n: usize| vec!["s is \"a\""; n].join(", ");
    let nested = format!(
        "type O = closed < O I >\n  by \"o\"\n  where O(I(s)): {}\n  ok O(I(\"a\"))\n  bad O(I(\"b\"))\n\
         type I = closed < I String >\n  by \"i\"\n  where I(s): {}\n  ok I(\"a\")\n  bad I(\"b\")\n",
        reads(17),
        reads(16)
    );
    let steps = "the clause of O and those of the types inside take 66 steps for each character of an argument, \
                 at most 64 (rules.md §7.5)";
    assert_eq!(message(&nested), format!("3:3: {steps}"));
}
