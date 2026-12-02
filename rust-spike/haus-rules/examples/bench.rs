//! Rough timings (release build): compiling time.rules, checks per value,
//! hostile data and rules at the limits.
//!
//!   cargo run --release --example bench

use std::hint::black_box;
use std::time::{Duration, Instant};

use haus_rules::Rules;

const TIME_RULES: &str = include_str!("../../time.rules");

fn per(total: Duration, n: u32) -> String {
    let ns = total.as_nanos() as f64 / f64::from(n);
    if ns > 1e6 {
        format!("{:.1} ms", ns / 1e6)
    } else if ns > 1e3 {
        format!("{:.2} µs", ns / 1e3)
    } else {
        format!("{ns:.0} ns")
    }
}

fn time<T>(n: u32, mut f: impl FnMut() -> T) -> Duration {
    let t = Instant::now();
    for _ in 0..n {
        black_box(f());
    }
    t.elapsed()
}

fn one(src: &str) -> Rules {
    Rules::compile(src).unwrap_or_else(|e| panic!("{e}"))
}

fn clause(pattern: &str) -> String {
    format!("type T = closed < T String > where T(s): s is {pattern}")
}

fn main() {
    let cold = time(1, || one(TIME_RULES));
    let warm = time(200, || one(TIME_RULES));
    println!("compile time.rules: cold {}, warm {}", per(cold, 1), per(warm, 200));

    let r = one(TIME_RULES);
    let cases = [
        ("Instant", "2026-11-09T14:30:00.250+01:00"),
        ("Instant", "2026-11-09T14:30:00Z"),
        ("Instant", "2026-02-30T14:30:00Z"),
        ("Duration", "PT1H30M"),
        ("Duration", "-P1Y2M3W4DT5H6M7.890S"),
        ("Duration", "P1DT0S"),
        ("ZonedDateTime", "2027-03-29T10:00:00+01:00[Europe/Lisbon]"),
        ("Date", "2026-11-09"),
    ];
    for (ty, text) in cases {
        let n = 1_000_000;
        let d = time(n, || r.check(black_box(ty), black_box(text)).is_ok());
        println!("check {ty}({text:?}): {} ({})", per(d, n), if r.check(ty, text).is_ok() { "ok" } else { "no" });
    }

    let huge = "a".repeat(16 * 1024 * 1024);
    let d = time(10, || r.check("TimeZone", &huge).is_ok());
    println!("TimeZone, 16 Mi characters (length first): {}", per(d, 10));
    let unbounded = one(&format!(
        "{}\ntype Z = closed < Z String > where Z(s): s is alpha zone_char* (\"/\" zone_part)*",
        TIME_RULES
            .lines()
            .filter(|l| !l.trim_start().starts_with("ok") && !l.trim_start().starts_with("bad"))
            .collect::<Vec<_>>()
            .join("\n")
    ));
    let d = time(3, || unbounded.check("Z", &huge).is_ok());
    println!(
        "a zone name without len, 16 Mi characters (matched): {} = {:.1} ns per character",
        per(d, 3),
        d.as_nanos() as f64 / 3.0 / huge.len() as f64
    );

    println!("\nrules at the limits:");
    limit(
        "1024 positions, deterministic",
        &clause("digit*255 digit*255 digit*255 digit*255 digit*4"),
        &"7".repeat(1024),
    );
    limit(
        "1024 positions, ~1020 live at once",
        &clause("(digit | \"x\")* digit*255 digit*255 digit*255 digit*252 \"y\""),
        &("7".repeat(4096) + "y"),
    );
    let mut nested = "(digit | \"x\")* digit*221 \"y\"".to_string();
    for i in 0..32 {
        nested = format!("{{c{i}: {nested}}}");
    }
    limit("256 positions x 32 captures, ~222 live", &clause(&nested), &("7".repeat(4096) + "y"));
    let alts: Vec<String> = (0..1024).map(|i| format!("\"{}\"", char::from_u32(0x4e00 + i).unwrap())).collect();
    limit("1024 starred positions (1M edges)", &clause(&format!("({})*", alts.join(" | "))), &"\u{4e00}".repeat(4096));
    let alts_digit: Vec<String> = (0..1023).map(|_| "\"0\"..\"9\"".to_string()).collect();
    let src = clause(&format!("(\"x\" | {})*", alts_digit.join(" | ")));
    let t = Instant::now();
    let e = Rules::compile(&src).unwrap_err();
    println!(
        "  1024 starred overlapping positions: rejected in {:?} ({})",
        t.elapsed(),
        &e.message[..40.min(e.message.len())]
    );

    let mut fns = String::from("fn f0(x) = x + x\n");
    for i in 1..10 {
        fns += &format!("fn f{i}(x) = f{}(x) + f{}(x)\n", i - 1, i - 1);
    }
    let src = format!(
        "{fns}type T = closed < T String > where T(s): f9(len(s)) > 0, len(s) + len(s) + len(s) + len(s) + len(s) > 0"
    );
    limit("4094 condition nodes", &src, "abc");
}

fn limit(name: &str, src: &str, text: &str) {
    let t = Instant::now();
    let r = one(src);
    let load = t.elapsed();
    let n = 20;
    let d = time(n, || r.check("T", text).is_ok());
    let chars = text.chars().count() as f64;
    println!(
        "  {name}: load {load:?}; check {} ({:.1} ns per character, {})",
        per(d, n),
        d.as_nanos() as f64 / f64::from(n) / chars,
        if r.check("T", text).is_ok() { "ok" } else { "no" }
    );
}
