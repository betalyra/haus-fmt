//! The work of loading and of decoding (spec §14, "The work of loading";
//! §15, "The cost of decoding"): linear, whatever the schema, and nothing a
//! schema's size controls is followed on the call stack.

use haus::{ErrorCode as Code, Value};
use haus_schema::{Schema, Segment};
use std::time::{Duration, Instant};

fn load(text: &str) -> Schema {
    Schema::parse(text).unwrap_or_else(|e| panic!("{e}"))
}

fn value(text: &str) -> Value {
    haus::parse_one(text).unwrap_or_else(|e| panic!("{e}"))
}

/// `f` on a thread with a stack of 512 KiB (spec §7.3); a debug build uses several times the stack.
fn on_a_small_stack(f: impl FnOnce() + Send + 'static) {
    let kib = if cfg!(debug_assertions) { 2048 } else { 512 };
    let thread = std::thread::Builder::new().stack_size(kib << 10).spawn(f).expect("spawns");
    thread.join().expect("no stack overflow, and no failure");
}

/// A debug build is many times slower.
fn within(ms: u64) -> Duration {
    Duration::from_millis(if cfg!(debug_assertions) { 20 * ms } else { ms })
}

fn lines(n: usize, line: impl Fn(usize) -> String) -> String {
    (0..n).map(line).collect()
}

#[test]
fn references_are_not_followed_on_the_stack() {
    const N: usize = 40_000;
    on_a_small_stack(|| {
        // Each is loaded, used, its warnings read, and freed.
        let records = lines(N, |i| format!("type N{i} = {{ x?: N{} }}\n", i + 1)) + &format!("type N{N} = Int");
        let schema = load(&records);
        assert!(schema.decode("N0", &value("{ x: { x: {} } }")).is_ok());
        assert!(schema.decode("N0", &value("{ x: { x: 1 } }")).is_err());
        assert!(!schema.has_secret("N0"));
        let aliases = lines(N, |i| format!("type A{i} = A{}\n", i + 1)) + &format!("type A{N} = Secret Int");
        let schema = load(&aliases);
        assert_eq!(schema.decode("A0", &value("\"x\"")).unwrap_err().code, Code::InvalidSecret);
        assert!(schema.has_secret("A0"));
        // Each instance stands for one with a bigger argument.
        let grown = "type G0 a = { z: a }\n".to_owned()
            + &lines(N / 4, |i| format!("type G{} a = G{i} (Array a)\n", i + 1))
            + &format!("type Root = G{} Int", N / 4);
        let schema = load(&grown);
        let e = schema.decode("Root", &value("{ z: 1 }")).unwrap_err();
        assert_eq!(e.message, "expected Array (Array (Array (Array (Array (Array (Array …)))))), found the number 1");
        let variants = lines(N, |i| format!("type V{i} = closed < V V{} | W >\n", i + 1)) + &format!("type V{N} = Int");
        assert!(load(&variants).decode("V0", &value("V(V(W))")).is_ok());
    });
}

/// The `Secret`s around a value are 4 at most, at each level of the 256.
#[test]
fn nested_secrets_are_not_followed_on_the_stack() {
    on_a_small_stack(|| {
        let secrets = lines(4, |i| format!("type S{i} = Secret S{}\n", i + 1));
        let schema = load(&format!("{secrets}type S4 = {{ x?: S0 }}\ntype L = {{ next: S0 }}"));
        let deep = value(&format!("{}{{}}{}", "{ x: ".repeat(250), " }".repeat(250)));
        assert!(schema.decode("S0", &deep).is_ok());
        let wrong = value(&format!("{}1{}", "{ x: ".repeat(250), " }".repeat(250)));
        let e = schema.decode("L", &Value::record([("next", wrong)]).unwrap()).unwrap_err();
        assert_eq!((e.code, e.path_string()), (Code::InvalidSecret, "$.next".to_owned()));
    });
}

/// Values nested to the depth limit, through each kind of type (spec §7.3).
#[test]
fn the_deepest_values() {
    let cases = [
        ("type R = Array R", "[", "]", "[]"),
        ("type R = Map R", "{ x: ", " }", "{}"),
        ("type R = { x?: R }", "{ x: ", " }", "{}"),
        ("type R = { x?: Secret R }", "{ x: ", " }", "{}"),
        ("type R = < A { x: R } | B >", "A { x: ", " }", "[]"),
        ("type R = < A P | B >\ntype P = { x: R }", "A { x: ", " }", "[]"),
        ("type R = < A R | B >\n  by \"t\"\n  where A(_): 1 < 2\n  ok B\n  bad B", "A(", ")", "[]"),
        ("type R = Maybe R", "Some(", ")", "[]"),
        ("type R = Any", "[", "]", "[]"),
    ];
    for (text, open, close, last) in cases {
        on_a_small_stack(move || {
            let schema = load(text);
            // One less than the limit, and what the value at the end adds: an error or none.
            let deep = value(&format!("{}{last}{}", open.repeat(255), close.repeat(255)));
            let decoded = schema.decode("R", &deep);
            assert_eq!(decoded.is_ok(), schema.check("R", &[deep]).is_empty(), "{text}");
            drop(decoded.map(|d| (d.to_string(), d.reveal())));
        });
    }
}

#[test]
fn a_value_pays_nothing_for_what_a_type_lists() {
    let optional = lines(60_000, |i| format!("f{i}?: Int, "));
    let tags = lines(60_000, |i| format!("| T{i} "));
    let aliases = lines(20_000, |i| format!("type A{i} = A{}\n", i + 1));
    let schema = load(&format!(
        "type R = {{ {optional} }}\ntype V = < {tags} >\n{aliases}type A20000 = R\n\
         type Root = {{ r: Array A0, v: Array V }}"
    ));
    let list = |x: &str| Value::array(vec![value(x); 50_000]).unwrap();
    let all = Value::record([("r", list("{}")), ("v", list("T59999"))]).unwrap();
    let start = Instant::now();
    assert!(schema.decode("Root", &all).is_ok());
    assert!(schema.check("Root", std::slice::from_ref(&all)).is_empty());
    assert!(start.elapsed() < within(200), "{:?}", start.elapsed());
}

/// What is wrong is looked for only as far as it is reported.
#[test]
fn errors_cost_no_more_than_they_say() {
    let required = lines(20_000, |i| format!("f{i}: Int, "));
    let schema = load(&format!(
        "type R = closed {{ {required} }}\ntype Root = Array R\ntype Hidden = Array (Secret (Array R))\n\
         type M = Map (Array Int)"
    ));
    let start = Instant::now();
    let records = Value::array(vec![value("{ x: 1 }"); 20_000]).unwrap();
    let report = schema.check_report("Root", std::slice::from_ref(&records), &Default::default());
    assert!(report.stopped && report.issues.len() == 200);
    assert!(report.issues.iter().all(|i| i.message.len() < 100));
    // In a secret, only that there is an error.
    let some = Value::array(vec![value("{ x: 1 }"); 200]).unwrap();
    let hidden = Value::array(vec![some; 200]).unwrap();
    let issues = schema.check("Hidden", &[hidden]);
    assert_eq!((issues.len(), issues[0].code), (200, Code::InvalidSecret));
    assert!(start.elapsed() < within(400), "{:?}", start.elapsed());
    // The errors under one long key share it.
    let key = "k".repeat(4_000_000);
    let map = Value::record([(key.clone(), Value::array(vec![value("\"x\""); 300]).unwrap())]).unwrap();
    let issues = schema.check("M", &[map]);
    let shared = |i: usize| match &issues[i].path[0] {
        Segment::Field(k) => k.clone(),
        Segment::Index(_) => panic!("a key"),
    };
    assert_eq!((issues.len(), shared(0).len()), (200, key.len()));
    assert!(std::sync::Arc::ptr_eq(&shared(0), &shared(199)));
    assert_eq!(issues[3].path_string(), format!("$[\"{}…\"][3]", "k".repeat(39)));
}

/// A schema as expensive to check as the limits allow (rules.md §7.4, §7.5,
/// spec §14) stays within the meter of spec §9.8.
#[test]
fn no_schema_that_loads_exceeds_the_meter() {
    // 64 steps for each character, 96 operations, inside 4 Secrets.
    let secrets = lines(3, |i| format!("type S{i} = Secret S{}\n", i + 1));
    let schema = load(&format!(
        "chars c = \"a\" | \"b\"\n\
         type T = closed < T String >\n  by \"t\"\n  where T(s): s is c* \"a\" c*29, len(s){} > 0, s != \"\"\n  \
         ok T(\"{}\")\n  bad T(\"\")\n{secrets}type S3 = Secret T\ntype Root = Array S0",
        " + 1".repeat(92),
        "a".repeat(31)
    ));
    let cost = schema.report();
    assert!(cost.contains(&"type ./schema#T 3 96".to_owned()), "{cost:?}");
    assert!(cost.contains(&"argument ./schema#T T $[0] 64".to_owned()), "{cost:?}");
    for (items, length) in [(1, 31), (1, 200_000), (2_000, 31), (3, 5_000)] {
        let item = value(&format!("T(\"{}\")", "a".repeat(length)));
        let all = Value::array(vec![item; items]).unwrap();
        schema.decode("Root", &all).unwrap_or_else(|e| panic!("{items} × {length}: {e}"));
    }
}

/// A long name costs its length once, however many members copy it, and
/// names made to collide cost no more than others.
#[test]
fn names_are_read_once() {
    let start = Instant::now();
    let copies = lines(20_000, |i| format!("type S{i} = {{ ...R0 }}\n"));
    load(&format!("type R0 = {{ \"{}\": Int }}\n{copies}", "k".repeat(500_000)));
    // Many arguments, copied with their case.
    let copies = lines(10_000, |i| format!("type W{i} = < ...V >\n"));
    let schema = load(&format!("type V = < T{} >\n{copies}", " Int".repeat(50_000)));
    assert!(!schema.has_secret("W1"));
    assert!(start.elapsed() < within(500), "{:?}", start.elapsed());
}

/// What is written and has no effect costs its text at most, and no more
/// for each type that uses it.
#[test]
fn what_has_no_effect_costs_its_text() {
    let instances = lines(10_000, |i| format!("type A{i} = {{}}\ntype B{i} = T A{i}\n"));
    let start = Instant::now();
    load(&format!("type E = {{}}\ntype T a = {{ {} }}\n{instances}", "...E, ".repeat(60_000)));
    load(&format!("type E = < >\ntype T a = < {} >\n{instances}", "| ...E ".repeat(60_000)));
    let rule = |head: &str, conditions: &str| {
        format!("{head}type T = closed < T String > by \"t\" where T(s): {conditions} ok T(\"x\") bad T(\"y\")")
    };
    let big = "pattern big = (\"a\"*255)*4\n";
    load(&rule(big, "s is {c: \"x\"} big*0 (big \"y\")*0"));
    load(&rule("fn f(a) = 1 < 2\n", &format!("f({} 1) and s == \"x\"", "1 + ".repeat(200_000))));
    // Over the budget: refused before it is built.
    for pattern in ["(\"a\"*0..99999999999)*0", "(\"\"*99999999999999999999)*0", &" big*0".repeat(100_000)] {
        let e = Schema::parse(&rule(big, &format!("s is \"x\" {pattern}"))).unwrap_err();
        assert_eq!(e.code(), Some(Code::SchemaTooLarge));
    }
    assert!(start.elapsed() < within(1000), "{:?}", start.elapsed());
}
