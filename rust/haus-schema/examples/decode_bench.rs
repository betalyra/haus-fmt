//! Temporary: decode speed of schemas without rules (B2 gate, before/after).
use std::time::Instant;

fn main() {
    let dir = std::env::args().nth(1).expect("dir");
    for source in ["github-rest", "kubernetes"] {
        let schema_text = std::fs::read_to_string(format!("{dir}/{source}.schema.haus")).unwrap();
        let schema = haus_schema::Schema::parse(&schema_text).unwrap();
        let docs: Vec<(String, haus::Value)> = std::fs::read_to_string(format!("{dir}/{source}.docs"))
            .unwrap()
            .lines()
            .map(|l| {
                let (root, text) = l.split_once('\t').unwrap();
                (root.to_owned(), haus::parse_one(text).unwrap())
            })
            .collect();
        let round = || docs.iter().filter(|(root, v)| schema.decode(root, v).is_ok()).count();
        let ok = round();
        let mut best = f64::MAX;
        for _ in 0..7 {
            let t = Instant::now();
            for _ in 0..10 {
                std::hint::black_box(round());
            }
            best = best.min(t.elapsed().as_secs_f64() / 10.0);
        }
        let checks = || docs.iter().map(|(root, v)| schema.check(root, std::slice::from_ref(v)).len()).sum::<usize>();
        let mut best_check = f64::MAX;
        for _ in 0..7 {
            let t = Instant::now();
            for _ in 0..10 {
                std::hint::black_box(checks());
            }
            best_check = best_check.min(t.elapsed().as_secs_f64() / 10.0);
        }
        println!(
            "{source}: {} docs ({ok} ok), decode {:.3} ms, check {:.3} ms",
            docs.len(),
            best * 1e3,
            best_check * 1e3
        );
    }
}
