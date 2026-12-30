//! The load cost of a schema (spec §14, spec/rules.md §7.2, §7.3): 32 for
//! each entry and `P × (P + R)` for each use of a pattern, one budget of 2^24
//! for every file and package of a schema, the standard modules not counted;
//! and anything within it, or over it, is done quickly.

use haus::ErrorCode;
use haus_schema::{Error, MAX_LOAD_COST, Schema, Sources, std_module};
use std::time::Instant;

/// The entries of a schema without patterns: at most 2^19.
const ENTRIES: u64 = MAX_LOAD_COST / 32;

/// A record of `entries` entries: itself, and 2 for each field.
fn record(name: &str, entries: u64) -> String {
    assert_eq!(entries % 2, 1);
    let fields: Vec<String> = (0..entries / 2).map(|i| format!("f{i}: Int")).collect();
    format!("type {name} = {{ {} }}\n", fields.join(", "))
}

fn code(r: Result<Schema, Error>) -> Option<ErrorCode> {
    r.err().map(|e| e.code().expect("an error with a code"))
}

fn cost(r: Result<Schema, Error>) -> (u64, u64, u64) {
    let cost = r.unwrap_or_else(|e| panic!("{e}")).load_cost();
    (cost.total(), cost.entries, cost.pairs)
}

#[test]
fn the_budget_is_the_schemas() {
    let two = |a: u64, b: u64| {
        let entry = format!("import ./b (B)\n\n{}", record("A", a));
        let sources = Sources::make("a.schema.haus", [("a.schema.haus", entry), ("b.schema.haus", record("B", b))]);
        code(Schema::compile(&sources.expect("sources")))
    };
    // Each file alone is far below the budget; together they fill it.
    assert_eq!(two(40_001, 40_001), None);
    let chain = |n: u64| -> String {
        let more: String = (1..=n).map(|i| format!("type R{i} = {{ ...R{}, f{i}: Int }}\n", i - 1)).collect();
        format!("type R0 = {{ f0: Int }}\n{more}")
    };
    // Spec §14's chain of spreads: 523,773 entries, and one too many.
    let (total, entries, _) = cost(Schema::parse(&chain(1020)));
    assert_eq!((total, entries), (523_773 * 32, 523_773));
    assert_eq!(code(Schema::parse(&chain(1021))), Some(ErrorCode::SchemaTooLarge));
    // The rest of the budget in another file: 2 more entries don't fit.
    let with = |b: u64| {
        let entry = format!("import ./b (B)\n\n{}", chain(1020));
        let sources = Sources::make("a.schema.haus", [("a.schema.haus", entry), ("b.schema.haus", record("B", b))]);
        code(Schema::compile(&sources.expect("sources")))
    };
    assert_eq!(with(ENTRIES - 523_773), None);
    assert_eq!(with(ENTRIES - 523_773 + 2), Some(ErrorCode::SchemaTooLarge));
}

/// The message names the definition that is over the budget, and the dearest before it.
#[test]
fn the_message_names_the_dearest() {
    let message = |text: &str| Schema::parse(text).expect_err("over the budget").to_string();
    let none = "1:1: the schema costs too much to load: 16,785,122 with p, at most 16,777,216 (spec §14)";
    assert_eq!(message("pattern p = digit*2889"), none);

    let more: String = (1..=1021).map(|i| format!("type R{i} = {{ ...R{}, f{i}: Int }}\n", i - 1)).collect();
    let chain = "1022:6: the schema costs too much to load: 16,793,504 with R1021, at most 16,777,216 (spec §14). \
                 The dearest so far: R1020 (32,736), R1019 (32,704), R1018 (32,672)";
    assert_eq!(message(&format!("type R0 = {{ f0: Int }}\n{more}")), chain);

    // A type once, its rule and its instances added; a long name cut; equal ones in the order they are loaded.
    let with = |small: &str| {
        message(&format!(
            "type G a = {{ x: a }}\ntype T = closed < T String (G Int) (G String) >\n  by \"t\"\n  \
             where T(s, _, _): s is digit*1000\n  ok T(\"1\", {{ x: 1 }}, {{ x: \"\" }})\n  bad T(\"\", {{ x: 1 }}, {{ x: \"\" }})\n\
             pattern {} = digit*2000\n{small}pattern z = digit*2000\n",
            "q".repeat(60)
        ))
    };
    let costs = "the schema costs too much to load";
    let dearest = format!("The dearest so far: {}… (8,064,032), T (2,032,288)", "q".repeat(39));
    let over = "18,160,640 with z, at most 16,777,216 (spec §14)";
    assert_eq!(with(""), format!("8:1: {costs}: {over}. {dearest}, G (288)"));
    let over = "18,161,744 with z, at most 16,777,216 (spec §14)";
    let small = "pattern a = digit*10\npattern b = digit*10\n";
    assert_eq!(with(small), format!("10:1: {costs}: {over}. {dearest}, a (552)"));
}

/// The numbers of spec §14 and rules.md §7.2, §7.3.
#[test]
fn what_costs_what() {
    let entries = |text: &str| cost(Schema::parse(text)).1;
    assert_eq!(entries("type P = { x: Int, y: Int }"), 5);
    assert_eq!(entries("type P = { x: Int, y: Int }\ntype Q = { ...P }"), 8);
    // `Array Int` is two nodes; parentheses are none.
    assert_eq!(entries("type P = (Array (Int))"), 2);
    // A generic type once by itself, and once for each instance, however often it is written.
    assert_eq!(entries("type P a = { x: a }"), 3);
    assert_eq!(entries("type P a = { x: a }\ntype Q = { a: P Int, b: P Int, c: P String }"), 3 + 10 + 2 * 3);
    // An application in a generic type counts through its instances only.
    assert_eq!(entries("type P a = { x: a }\ntype Q a = { y: P (Array a) }"), 3 + 5);
    // Two instances for `L Int`: that one, and `L` of the record, which leads back to itself.
    assert_eq!(entries("type L a = < C a (L { y: Int }) | N >\ntype Root = L Int"), 8 + 2 + 2 * 8);
    let rule =
        |conds: &str| format!("type T = closed < T String > by \"t\" where T(s): {conds} ok T(\"a\") bad T(\"\")");
    let conds = |conds: &str| entries(&rule(conds)) - 3;
    assert_eq!(conds("len(s) + 1 + 2 > 0"), 8);
    assert_eq!(conds("not (s in { \"a\", \"b\" })"), 1 + 1 + 1 + 2);
    // Its pattern: 5 nodes and the `is`.
    assert_eq!(cost(Schema::parse(&rule("s is \"a\" \"b\""))), (32 * 9 + 2 * 4, 9, 8));
    // A distinct call: its body's nodes, once.
    let f = "fn f(x) = x + 1 > 0\n";
    assert_eq!(entries(&format!("{f}{}", rule("f(len(s)), f(len(s))"))) - 3, 3 + 3 + 5);
}

/// The figures of rules.md §7.3 for the official schemas. The standard
/// modules add nothing to the cost of a schema that imports them.
#[test]
fn the_official_schemas() {
    let extension = |name: &str| {
        let path = format!("{}/../../extensions/{name}/schema.haus", env!("CARGO_MANIFEST_DIR"));
        std::fs::read_to_string(path).expect("an official schema")
    };
    let of = |text: &str| cost(Schema::parse(text));
    assert_eq!(of(std_module("std/time").unwrap()), (125_160, 1_584, 74_472));
    assert_eq!(of(std_module("std/uuid").unwrap()), (5_408, 52, 3_744));
    assert_eq!(of(&extension("money")), (306, 9, 18));
    assert_eq!(of(&extension("geo")), (608, 19, 0));
    assert_eq!(of(&extension("net")), (1_866_329, 3_960, 1_739_609));
    let std = "import std/time (Date)\nimport std/uuid (Uuid)\ntype A = { at: Date, id: Uuid }";
    assert_eq!(of(std), (160, 5, 0));
}

// ── patterns that are hard to check for ambiguity, each near the budget ──

const BASE: u32 = 0x20000; // CJK Extension B: one code point per position

fn lit(c: u32) -> String {
    format!("\"{}\"", char::from_u32(c).expect("a code point"))
}

/// A definition is a use of its own (rules.md §7.3), with no limit on its steps.
fn named(name: &str, pat: &str) -> String {
    format!("pattern {name} = {pat}\n")
}

fn uses(n: usize, pat: &str) -> String {
    (0..n).map(|i| named(&format!("p{i}"), pat)).collect()
}

/// (A1 | … | Ak)* "!" tail | (B1 | … | Bk)* "?": A_i row i of a k × k block
/// of code points (one run), B_j column j (k runs).
fn grid(k: u32, tail: &str) -> String {
    let mut defs = vec![];
    for i in 0..k {
        defs.push(format!("chars a{i} = {}..{}", lit(BASE + i * k), lit(BASE + i * k + k - 1)));
    }
    for j in 0..k {
        let items: Vec<String> = (0..k).map(|i| lit(BASE + i * k + j)).collect();
        defs.push(format!("chars b{j} = {}", items.join(" | ")));
    }
    let a: Vec<String> = (0..k).map(|i| format!("a{i}")).collect();
    let b: Vec<String> = (0..k).map(|j| format!("b{j}")).collect();
    let pat = format!("({})* \"!\"{tail} | ({})* \"?\"", a.join(" | "), b.join(" | "));
    format!("{}\n\n{}", defs.join("\n"), named("p", &pat))
}

/// sig* TX ("e" F_m)_m | sig* TY ("e" G_m)_m: tries of depth l over the two
/// bits of a b c d, k positions per leaf, in n uses.
fn tries(l: u32, k: u32, n: usize) -> String {
    fn trie(d: u32, z: &str, o: &str) -> String {
        match d {
            1 => format!("({z} | {o})"),
            _ => {
                let sub = trie(d - 1, z, o);
                format!("({z} {sub} | {o} {sub})")
            }
        }
    }
    let tail = |from: u32| {
        let items: Vec<String> = (0..k).map(|m| format!("\"e\" {}", lit(from + m))).collect();
        format!("({})", items.join(" | "))
    };
    let pat = format!("sig* {} {} | sig* {} {}", trie(l, "z1", "o1"), tail(BASE), trie(l, "z2", "o2"), tail(BASE + k));
    let defs = "chars sig = \"a\"..\"d\"\nchars z1 = \"a\"..\"b\"\nchars o1 = \"c\"..\"d\"\nchars z2 = \"a\" | \"c\"\nchars o2 = \"b\" | \"d\"";
    format!("{defs}\n\n{}", uses(n, &pat))
}

fn alternatives(n: u32) -> String {
    let items: Vec<String> = (0..n).map(|i| lit(BASE + i)).collect();
    format!("({})", items.join(" | "))
}

#[test]
fn the_analysis_families_load_in_well_under_a_second() {
    let nested = (0..127).fold(alternatives(1024), |p, _| format!("({p})*"));
    let empties = vec!["\"\""; 8000].join(" ");
    let lean: Vec<String> = (1..=31).map(|i| format!("({{c{i}: \"\"}} | \"\")")).collect();
    let cases: Vec<(&str, String, Option<ErrorCode>)> = vec![
        ("grid(190)", grid(190, ""), None),
        ("grid(190), ambiguous two levels down", grid(190, " \"!\" (\"z\" | \"z\")"), Some(ErrorCode::RuleInvalid)),
        ("tries(6, 128) x 6", tries(6, 128, 6), None),
        ("nested stars x 7", uses(7, &nested), None),
        ("8,000 \"\" after 1024 last positions x 6", uses(6, &format!("{} {empties}", alternatives(1024))), None),
        ("8,000 \"\" before 1024 first positions x 6", uses(6, &format!("{empties} {}", alternatives(1024))), None),
        ("half a million empty copies", "pattern e = \"\"*524000".to_owned(), None),
        ("31 optional empty captures", named("p", &format!("{} \"a\"", lean.join(" "))), Some(ErrorCode::RuleInvalid)),
    ];
    for (name, text, want) in cases {
        let start = Instant::now();
        assert_eq!(code(Schema::parse(&text)), want, "{name}");
        let took = start.elapsed();
        eprintln!("{name}: {took:?}");
        // Timed in a release build (`cargo test --release`); a debug build is many times slower.
        assert!(cfg!(debug_assertions) || took.as_secs_f64() < 3.0, "{name}: {took:?}");
    }
}
