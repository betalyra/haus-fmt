//! The rule language (spec/rules.md) in haus-fmt-schema: rules load with
//! their schema, and every decoder checks them (§9): decoding, streams,
//! check-only, encoding; arguments of every kind (§4.2, §6.6); and loading
//! deep text without recursing (§7.7). The conformance suite's cases run
//! through the batch runner (tests/rules_suite.rs).

use haus::{ErrorCode as Code, Rejection, Value};
use haus_schema::{Schema, syntax};

const GEO: &str = include_str!("../../../test-suite/rules/schemas/geo.schema.haus");
const MONEY: &str = include_str!("../../../test-suite/rules/schemas/money.schema.haus");
const STD_TIME: &str = include_str!("../../../test-suite/rules/schemas/std-time.schema.haus");
const STD_UUID: &str = include_str!("../../../test-suite/rules/schemas/std-uuid.schema.haus");

fn value(text: &str) -> Value {
    haus::parse_one(text).unwrap_or_else(|e| panic!("{text}: {e}"))
}

/// The result of decoding `text` as `ty`: Ok, or the code, path and message of the error.
fn decode(schema: &Schema, ty: &str, text: &str) -> Result<(), (Code, String, String)> {
    schema.decode(ty, &value(text)).map(|_| ()).map_err(|e| (e.code, e.path_string(), e.message.clone()))
}

fn rejected(path: &str, message: &str) -> Result<(), (Code, String, String)> {
    Err((Code::RuleRejected, path.to_owned(), message.to_owned()))
}

/// Every `ok` example decodes with every rule; every `bad` one is rejected
/// by its type's own rule, at `$` (rules.md §10).
#[test]
fn the_examples_of_the_official_schemas_hold() {
    for src in [GEO, MONEY, STD_TIME, STD_UUID] {
        let schema = Schema::parse(src).unwrap_or_else(|e| panic!("{e}"));
        let file = syntax::parse(src).expect("parses");
        let mut seen = 0;
        for t in &file.types {
            let Some(rule) = &t.rule else { continue };
            for x in &rule.examples {
                seen += 1;
                let got = schema.decode(&t.name, &x.value);
                match (x.ok, got) {
                    (true, Ok(_)) => {}
                    (false, Err(e)) => {
                        assert_eq!((e.code, e.path_string().as_str()), (Code::RuleRejected, "$"), "{}: {e}", t.name);
                        assert!(matches!(e.rejection(), Some(Rejection::Rule { .. })), "{e:?}");
                    }
                    (ok, got) => panic!("{}: {} example {:?}: {got:?}", t.name, if ok { "ok" } else { "bad" }, x.value),
                }
            }
        }
        assert!(seen > 0);
    }
}

#[test]
fn a_parts_rule_comes_first_at_its_place() {
    let schema = Schema::parse(GEO).unwrap();
    let lat = "the latitude is not between -90 and 90";
    assert_eq!(decode(&schema, "BBox", "BBox(LatLng(0, 0), LatLng(91, 1))"), rejected("$[1]", lat));
    assert_eq!(decode(&schema, "BBox", "BBox(LatLng(91, 0), LatLng(0, 1))"), rejected("$[0]", lat));
    let south = "the south edge is north of the north edge";
    assert_eq!(decode(&schema, "BBox", "BBox(LatLng(10, 0), LatLng(0, 1))"), rejected("$", south));
    // The shape first: a part that isn't one is no rule's.
    assert_eq!(decode(&schema, "BBox", "BBox(LatLng(1), LatLng(2, 1))").map_err(|e| e.0), Err(Code::WrongPayload));
    // Inside records, arrays and maps, at the value's place.
    let wrapped = format!("{GEO}\ntype Trip = {{ stops: Array LatLng, at: Map LatLng }}");
    let schema = Schema::parse(&wrapped).unwrap();
    assert_eq!(
        decode(&schema, "Trip", "{ stops: [LatLng(1, 2), LatLng(1, 200)], at: {} }"),
        rejected("$.stops[1]", "the longitude is not between -180 and 180")
    );
    assert_eq!(decode(&schema, "Trip", "{ stops: [], at: { home: LatLng(-91, 0) } }"), rejected("$.at.home", lat));
}

#[test]
fn floats_compare_as_their_values() {
    let schema = Schema::parse(GEO).unwrap();
    let lat = "the latitude is not between -90 and 90";
    for ok in ["LatLng(-0, 0)", "LatLng(90.00000000000000001, 0)", "LatLng(90, 180)", "LatLng(-90, -180)"] {
        assert_eq!(decode(&schema, "LatLng", ok), Ok(()), "{ok}");
    }
    for bad in ["LatLng(NaN, 0)", "LatLng(Infinity, 0)", "LatLng(NegInfinity, 0)", "LatLng(90.0000001, 0)"] {
        assert_eq!(decode(&schema, "LatLng", bad), rejected("$", lat), "{bad}");
    }
    // A NaN fails every condition its name is written in, whatever it says (§6.6).
    let src = r#"
        type F = closed < F Float64 >
          by "test"
          where F(x): not (x > 90) otherwise "m", x == x otherwise "m2"
          ok F(1)
          bad F(91)
    "#;
    let schema = Schema::parse(src).unwrap();
    assert_eq!(decode(&schema, "F", "F(NaN)"), rejected("$", "m"));
    assert_eq!(decode(&schema, "F", "F(5)"), Ok(()));
}

#[test]
fn compared_only_numbers() {
    let src = r#"
        type P = closed < P Decimal Decimal UInt64 Int Float32 >
          by "test"
          where P(a, b, u, i, f):
            a == b otherwise "equal",
            u in {18446744073709551615} otherwise "u",
            i in {-5, 99999999999999999999} otherwise "i",
            f <= 16777216 otherwise "f"
          ok  P(19.90, 19.9, 18446744073709551615, -5, 1.5)
          bad P(1, 2, 18446744073709551615, -5, 0)
    "#;
    let schema = Schema::parse(src).unwrap_or_else(|e| panic!("{e} {:?}", e.code()));
    assert_eq!(decode(&schema, "P", "P(19.90, 19.9, 18446744073709551615, -5, 1.5)"), Ok(()));
    assert_eq!(decode(&schema, "P", "P(1e2, 100.0, 18446744073709551615, 99999999999999999999, 0)"), Ok(()));
    assert_eq!(decode(&schema, "P", "P(1, 2, 18446744073709551615, -5, 0)"), rejected("$", "equal"));
    assert_eq!(decode(&schema, "P", "P(1, 1, 18446744073709551614, -5, 0)"), rejected("$", "u"));
    assert_eq!(decode(&schema, "P", "P(1, 1, 18446744073709551615, 5, 0)"), rejected("$", "i"));
    assert_eq!(decode(&schema, "P", "P(1, 1, 18446744073709551615, -5, Infinity)"), rejected("$", "f"));
    // A literal a float doesn't hold exactly or beyond 64 bits, arithmetic, two types: rule-invalid.
    for bad in ["f > 16777217", "i + 1 > 0", "a < u", "f in {16777217}", "u > 18446744073709551614"] {
        let src = src.replace("a == b otherwise \"equal\"", bad);
        assert_eq!(Schema::parse(&src).unwrap_err().code(), Some(Code::RuleInvalid), "{bad}");
    }
}

#[test]
fn integers_bytes_and_nested_binders() {
    let src = r#"
        type Pair = closed < Pair Int8 UInt32 >
        type Wrap = closed < Wrap Pair Bytes Int32 >
          by "test"
          where Wrap(Pair(a, b), bs, n):
            a + b < 300 otherwise "sum",
            len(bs) in 1..4 otherwise "bytes",
            n - a != 0 otherwise "n"
          ok  Wrap(Pair(1, 2), x"00", 0)
          bad Wrap(Pair(1, 2), x"", 0)
    "#;
    let schema = Schema::parse(src).unwrap_or_else(|e| panic!("{e} {:?}", e.code()));
    assert_eq!(decode(&schema, "Wrap", "Wrap(Pair(1, 2), x\"00\", 0)"), Ok(()));
    assert_eq!(decode(&schema, "Wrap", "Wrap(Pair(127, 200), x\"00\", 0)"), rejected("$", "sum"));
    assert_eq!(decode(&schema, "Wrap", "Wrap(Pair(1, 2), x\"0001020304\", 0)"), rejected("$", "bytes"));
    assert_eq!(decode(&schema, "Wrap", "Wrap(Pair(1, 2), x\"00\", 1)"), rejected("$", "n"));
    // A binder on a type that isn't a closed variant of one case.
    let open = src.replace("type Pair = closed < Pair", "type Pair = < Pair");
    assert_eq!(Schema::parse(&open).unwrap_err().code(), Some(Code::RuleInvalid));
}

#[test]
fn tag_clauses() {
    let schema = Schema::parse(MONEY).unwrap();
    assert_eq!(decode(&schema, "Money", "Money(19.99, EUR)"), Ok(()));
    let rejected_at = decode(&schema, "Money", "Money(19.99, Eur)");
    assert!(matches!(&rejected_at, Err((Code::RuleRejected, path, _)) if path == "$[1]"), "{rejected_at:?}");
    assert!(decode(&schema, "Currency", "CHF(1)").is_err());
}

#[test]
fn every_decoder_checks_the_rules() {
    let schema = Schema::parse(STD_UUID).unwrap();
    let good = "Uuid(\"f81d4fae-7dec-11d0-a765-00a0c91e6bf6\")";
    let bad = "Uuid(\"F81D4FAE-7DEC-11D0-A765-00A0C91E6BF6\")";
    assert!(decode(&schema, "Uuid", good).is_ok());
    // Decoding, with the type's id (a schema from text: ./schema, spec §13.3) and no rule name.
    let e = schema.decode("Uuid", &value(bad)).unwrap_err();
    assert_eq!(e.code, Code::RuleRejected);
    assert!(matches!(e.rejection(), Some(Rejection::Rule { type_id: "./schema#Uuid" })), "{e:?}");
    assert!(e.to_json().contains("\"type\":\"./schema#Uuid\"") && !e.to_json().contains("\"rule\""), "{}", e.to_json());
    // Check-only: the same error, with its place in the text.
    let issues = schema.check_text("Uuid", bad);
    assert_eq!(issues.iter().map(|i| i.code).collect::<Vec<_>>(), [Code::RuleRejected]);
    assert_eq!(issues[0].position.map(|p| (p.line, p.column)), Some((1, 1)));
    // A stream: each value at its index.
    let wrapped = format!("{STD_UUID}\ntype Ids = Stream Uuid");
    let schema = Schema::parse(&wrapped).unwrap();
    let e = schema.decode_stream("Ids", &[value(good), value(bad)]).unwrap_err();
    assert_eq!((e.code, e.path_string()), (Code::RuleRejected, "$[1]".to_owned()));
    // Encoding: a value the rule rejects can't be encoded.
    let decoded = Schema::parse("type Uuid = closed < Uuid String >").unwrap().decode("Uuid", &value(bad)).unwrap();
    let e = schema.encode("Uuid", &decoded).unwrap_err();
    assert_eq!(e.code, Code::CannotEncode);
    assert!(e.message.ends_with("(the rule of ./schema#Uuid)"), "{}", e.message);
    // Inside a Secret: invalid-secret, at the secret.
    let secret = format!("{STD_UUID}\ntype Key = {{ id: Secret Uuid }}");
    let schema = Schema::parse(&secret).unwrap();
    let e = schema.decode("Key", &value(&format!("{{ id: {bad} }}"))).unwrap_err();
    assert_eq!((e.code, e.path_string()), (Code::InvalidSecret, "$.id".to_owned()));
}

#[test]
fn rule_errors_are_at_the_definition() {
    let src = "type A = Int\n\ntype T = closed < T String >\n  by \"t\"\n  where T(s): s is \"a\"*256\n  ok T(\"a\")\n  bad T(\"b\")";
    let e = Schema::parse(src).unwrap_err();
    assert_eq!(e.code(), Some(Code::RuleTooLarge));
    assert_eq!(e.position().map(|p| p.0), Some(5), "{e}");
    // A syntax error of the rule language is one of the file's.
    let e = Schema::parse("type T = closed < T String > by \"t\" where T(s): s is ok T(\"a\")").unwrap_err();
    assert_eq!(e.code(), Some(Code::SchemaSyntax), "{e}");
    // Words of the rule language are no type parameters.
    let e = Schema::parse("type T in = < T in >").unwrap_err();
    assert_eq!(e.code(), Some(Code::SchemaSyntax), "{e}");
}

/// Text nested 2000 levels deep, and long operator chains, load (or fail
/// with `rule-too-large`) on a thread with a small stack: half of a spawned
/// thread's default 2 MiB (§7.7).
#[test]
fn deep_text_loads_on_half_a_stack() {
    let rule = |cond: &str| {
        format!("type T = closed < T String >\n  by \"t\"\n  where T(s): {cond}\n  ok T(\"a\")\n  bad T(\"b\")\n")
    };
    let deep = |open: &str, inner: &str, close: &str, n: usize| format!("{}{inner}{}", open.repeat(n), close.repeat(n));
    let chain = |n: usize| format!("len(s){} > 0", " + -1".repeat(n));
    let cases: Vec<(String, Option<Code>)> = vec![
        // Deeper than 128 after inlining: too large; deeper than 2000: too deep to read.
        (rule(&deep("(", "len(s) > 0", ")", 1999)), Some(Code::RuleTooLarge)),
        (rule(&deep("(", "len(s) > 0", ")", 5000)), Some(Code::RuleTooLarge)),
        (rule(&deep("not ", "len(s) > 0", "", 1999)), Some(Code::RuleTooLarge)),
        (rule(&format!("len(s) > {}", deep("-", "5", "", 1999))), Some(Code::RuleTooLarge)),
        (rule(&format!("s is {}", deep("(", "\"a\"", ")", 1999))), Some(Code::RuleTooLarge)),
        // Captures nested deep, each named x: bound twice, a step-2 error.
        (rule(&format!("s is {}", deep("{x: ", "\"a\"", "}", 1999))), Some(Code::RuleInvalid)),
        (rule(&deep("if len(s) > 0 then ", "len(s) > 0", " else len(s) > 1", 1999)), Some(Code::RuleTooLarge)),
        // A step-2 error comes before the nesting limit (step 3).
        (rule(&deep("(", "len(s) > \"x\"", ")", 1999)), Some(Code::RuleInvalid)),
        // Chains of any length: 2046 terms load, 20,000 are too large.
        (rule(&chain(2046)), None),
        (rule(&chain(20_000)), Some(Code::RuleTooLarge)),
        (rule(&format!("len(s) > 0{}", " and len(s) > 0".repeat(800))), None),
    ];
    let worker = std::thread::Builder::new().stack_size(1 << 20).spawn(move || {
        cases.iter().map(|(src, want)| (Schema::parse(src).err().and_then(|e| e.code()), *want)).collect::<Vec<_>>()
    });
    for (i, (got, want)) in worker.expect("spawns").join().expect("no stack overflow").into_iter().enumerate() {
        assert_eq!(got, want, "case {i}");
    }
}

/// A long chain evaluates without recursion, and the schema checks it per value.
#[test]
fn a_long_chain_checks_values() {
    let src = format!(
        "type T = closed < T String >\n  by \"t\"\n  where T(s): len(s){} > 0 otherwise \"short\"\n  ok T(\"{}\")\n  bad T(\"b\")\n",
        " + -1".repeat(2046),
        "a".repeat(2047)
    );
    let schema = Schema::parse(&src).unwrap_or_else(|e| panic!("{e}"));
    assert_eq!(decode(&schema, "T", &format!("T(\"{}\")", "a".repeat(2047))), Ok(()));
    assert_eq!(decode(&schema, "T", &format!("T(\"{}\")", "a".repeat(2046))), rejected("$", "short"));
}

/// A capture range's ends count as condition nodes before they are
/// evaluated (§7.4): a doubling chain of functions there is `rule-too-large`
/// at once, however long, instead of being evaluated.
#[test]
fn a_doubling_chain_in_a_range_end_is_too_large_at_once() {
    let fns: String = (2..=60).map(|i| format!("fn f{i}(x) = f{}(x) + f{}(x)\n", i - 1, i - 1)).collect();
    let rule = |n: usize| {
        format!(
            "fn f1(x) = x\n{fns}type T = closed < T String >\n  by \"t\"\n  where T(s): s is {{d: digit in 0..f{n}(0)}}\n  ok T(\"0\")\n  bad T(\"a\")\n"
        )
    };
    let start = std::time::Instant::now();
    assert_eq!(Schema::parse(&rule(60)).unwrap_err().code(), Some(Code::RuleTooLarge));
    assert_eq!(Schema::parse(&rule(13)).unwrap_err().code(), Some(Code::RuleTooLarge));
    // f12(0) is 4095 nodes, with the lower end 4096: it loads (but f13…f60 are uncalled).
    let e = Schema::parse(&rule(12)).unwrap_err();
    assert_eq!((e.code(), e.reason().contains("f13")), (Some(Code::RuleInvalid), true), "{e}");
    assert!(start.elapsed() < std::time::Duration::from_secs(2), "{:?}", start.elapsed());
}
