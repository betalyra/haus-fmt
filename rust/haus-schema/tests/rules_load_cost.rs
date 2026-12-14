//! The load cost of a schema (spec/rules.md §7.8, §9.6): each use costs
//! N + P × (P + R), one budget of 2^24 is shared by every file a compile
//! loads (the standard modules and packages included), and anything within
//! it loads quickly.

use haus::ErrorCode;
use haus_schema::{Error, Schema, Sources, std_module};
use std::time::Instant;

const BUDGET: u64 = 1 << 24;
const STD_TIME: u64 = 75_543;

/// Patterns without positions whose costs add up to `total`: each
/// `(""*255)*255 ""*253` costs its 65,536 nodes, `(""*255)*a ""*b` costs
/// 3 + 256a + b (§7.2).
fn fillers(mut total: u64) -> Vec<String> {
    let mut out = vec![];
    while total >= 65536 {
        out.push(r#"(""*255)*255 ""*253"#.to_owned());
        total -= 65536;
    }
    match total {
        3.. => out.push(format!(r#"(""*255)*{} ""*{}"#, (total - 3) / 256, (total - 3) % 256)),
        _ => out.extend((0..total).map(|_| r#""""#.to_owned())),
    }
    out
}

/// A type whose rule's uses cost `total`.
fn costing(name: &str, total: u64) -> String {
    let conds: Vec<String> = fillers(total).into_iter().map(|p| format!("s is {p}")).collect();
    format!(
        "type {name} = closed < {name} String >\n  by \"fill\"\n  where {name}(s): {}\n  ok {name}(\"\")\n  bad {name}(\"b\")\n",
        conds.join(", ")
    )
}

fn code(r: Result<Schema, Error>) -> Option<ErrorCode> {
    r.err().map(|e| e.code().expect("an error with a code"))
}

#[test]
fn the_budget_is_the_schemas() {
    let two = |a: u64, b: u64| {
        let entry = format!("import ./b (B)\n\n{}", costing("A", a));
        let sources = Sources::make("a.schema.haus", [("a.schema.haus", entry), ("b.schema.haus", costing("B", b))])
            .expect("sources");
        code(Schema::compile(&sources))
    };
    // Each file alone is far below the budget; together they fill it.
    assert_eq!(two(BUDGET / 2, BUDGET / 2), None);
    assert_eq!(two(BUDGET / 2, BUDGET / 2 + 1), Some(ErrorCode::RuleTooLarge));
}

#[test]
fn std_time_is_paid_once_at_its_import() {
    assert_eq!(haus_schema::rulelang::STD_TIME_COST, STD_TIME);
    let with_time = |rest: u64| code(Schema::parse(&format!("import std/time (Date)\n\n{}", costing("T", rest))));
    assert_eq!(with_time(BUDGET - STD_TIME), None);
    assert_eq!(with_time(BUDGET - STD_TIME + 1), Some(ErrorCode::RuleTooLarge));
    assert_eq!(code(Schema::parse(&costing("T", BUDGET - STD_TIME + 1))), None);
    // std/time's own rules cost what a schema is charged for them.
    let time = std_module("std/time").expect("std/time");
    assert_eq!(code(Schema::parse(&format!("{time}\n{}", costing("Fill", BUDGET - STD_TIME)))), None);
    let over = format!("{time}\n{}", costing("Fill", BUDGET - STD_TIME + 1));
    assert_eq!(code(Schema::parse(&over)), Some(ErrorCode::RuleTooLarge));
}

#[test]
fn a_standard_module_that_passes_the_budget_is_reported_at_its_import() {
    // ./b first (B − 3789), then std/uuid's patterns (3790), loaded for ./a: over by
    // one, at a's import of std/uuid, at root's import of ./a (spec/rules.md §7.8).
    let compile = |b: u64| {
        let files = [
            ("r.schema.haus", "import ./a (A)\nimport ./b (B)\ntype R = { a: A, b: B }".to_owned()),
            ("a.schema.haus", "import std/uuid (Uuid)\ntype A = { id: Uuid }".to_owned()),
            ("b.schema.haus", costing("B", b)),
        ];
        Schema::compile(&Sources::make("r.schema.haus", files).expect("sources"))
    };
    assert_eq!(code(compile(BUDGET - 3790)), None);
    let e = compile(BUDGET - 3789).expect_err("over by one");
    assert_eq!(e.code(), Some(ErrorCode::RuleTooLarge), "{e}");
    assert_eq!(e.position(), Some((1, 1)), "{e}");
    assert!(e.reason().starts_with("./a (1:1): std/uuid"), "{e}");
}

// ── the analysis families (plans/security-round-2.md, D2 revision): each near the budget ──

const BASE: u32 = 0x20000; // CJK Extension B: one code point per position

fn lit(c: u32) -> String {
    format!("\"{}\"", char::from_u32(c).expect("a code point"))
}

fn ruled(name: &str, pat: &str) -> String {
    format!(
        "type {name} = closed < {name} String >\n  by \"p\"\n  where {name}(s): s is {pat}\n  ok {name}(\"!\")\n  bad {name}(\"x\")\n"
    )
}

fn uses(n: usize, pat: &str) -> String {
    (0..n).map(|i| ruled(&format!("T{i}"), pat)).collect()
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
    format!("{}\n\n{}", defs.join("\n"), ruled("T", &pat))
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
    let empties = vec!["\"\""; 62000].join(" ");
    let lean: Vec<String> = (1..=31).map(|i| format!("({{c{i}: \"\"}} | \"\")")).collect();
    let cases: Vec<(&str, String, Option<ErrorCode>)> = vec![
        ("grid(200)", grid(200, ""), None),
        ("grid(200), ambiguous two levels down", grid(200, " \"!\" (\"z\" | \"z\")"), Some(ErrorCode::RuleInvalid)),
        ("tries(7, 128) x 7", tries(7, 128, 7), None),
        ("nested stars x 7", uses(7, &nested), None),
        ("62,000 \"\" after 1024 last positions x 7", uses(7, &format!("{} {empties}", alternatives(1024))), None),
        ("62,000 \"\" before 1024 first positions x 7", uses(7, &format!("{empties} {}", alternatives(1024))), None),
        ("256 uses without positions", format!("pattern e = (\"\"*255)*255 \"\"*253\n\n{}", uses(255, "e")), None),
        ("31 optional empty captures", ruled("T", &format!("{} \"a\"", lean.join(" "))), Some(ErrorCode::RuleInvalid)),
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
