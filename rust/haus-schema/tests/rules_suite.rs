//! The rules conformance suite (test-suite/rules, spec/rules.md) through the
//! batch format, in process: each section of each `cases/*.batch` file is run
//! by [`batch::run`], the runner `examples/rule_runner` prints, and its output
//! compared with the expected output, line by line (test-suite/rules/README.md,
//! "The .batch format"). `node test-suite/rules/check.ts -- RUNNER` runs the
//! same files through the built runner.

use haus_schema::rulelang::batch;
use std::path::{Path, PathBuf};

fn suite() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test-suite/rules")
}

/// One section: its title, rules file, cases and expected output.
struct Section {
    title: String,
    rules: Vec<u8>,
    cases: String,
    expected: Vec<String>,
}

/// The sections of a `.batch` file; text before the first marker is a comment.
fn sections(path: &Path) -> Vec<Section> {
    let text = std::fs::read_to_string(path).expect("a suite file");
    let joined = |lines: &[&str]| {
        let end = lines.iter().rposition(|l| !l.trim().is_empty()).map_or(0, |i| i + 1);
        lines[..end].iter().map(|l| format!("{l}\n")).collect::<String>()
    };
    let mut out = vec![];
    // The current section's marker and its parts' lines: rules, cases, expected.
    let mut current: Option<(String, String, [Vec<&str>; 3])> = None;
    let mut part = 0;
    let mut finish = |current: Option<(String, String, [Vec<&str>; 3])>| {
        if let Some((kind, title, [rules, cases, expected])) = current {
            let rules = match kind.as_str() {
                "rules" => joined(&rules).into_bytes(),
                "rules-file" => std::fs::read(suite().join(&title)).expect("a rules file"),
                _ => {
                    let digits: String = rules.concat().chars().filter(|c| !c.is_whitespace()).collect();
                    (0..digits.len())
                        .step_by(2)
                        .map(|i| u8::from_str_radix(&digits[i..i + 2], 16).expect("hex"))
                        .collect()
                }
            };
            let expected = expected.iter().filter(|l| !l.trim().is_empty()).map(|l| l.to_string()).collect();
            out.push(Section { title, rules, cases: joined(&cases), expected });
        }
    };
    for line in text.lines() {
        match line.strip_prefix("=== ") {
            Some(marker) => {
                let (kind, title) = marker.split_once(' ').unwrap_or((marker, ""));
                match kind {
                    "rules" | "rules-file" | "rules-hex" => {
                        finish(current.take());
                        current = Some((kind.to_owned(), title.to_owned(), Default::default()));
                        part = 0;
                    }
                    "cases" => part = 1,
                    "expected" => part = 2,
                    _ => panic!("unknown marker {line}"),
                }
            }
            None => {
                if let Some((_, _, parts)) = current.as_mut() {
                    parts[part].push(line);
                }
            }
        }
    }
    finish(current);
    out
}

#[test]
fn the_rules_suite_passes() {
    let mut files: Vec<PathBuf> = std::fs::read_dir(suite().join("cases"))
        .expect("the cases")
        .map(|e| e.expect("an entry").path())
        .filter(|p| p.extension().is_some_and(|e| e == "batch"))
        .collect();
    files.sort();
    let (mut count, mut failed) = (0, vec![]);
    for file in &files {
        for (k, s) in sections(file).iter().enumerate() {
            count += 1;
            let key = format!("{k:05}");
            let got: Vec<String> = batch::run(&key, &s.rules, &s.cases).lines().map(str::to_owned).collect();
            if got != s.expected {
                let name = file.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                failed.push(format!("{name} [{k}] {}:\n  want {:?}\n  got  {:?}", s.title, s.expected, got));
            }
        }
    }
    assert!(count >= 406, "{count} sections");
    assert!(failed.is_empty(), "{} of {count} sections failed:\n{}", failed.len(), failed.join("\n"));
}

/// `=TYPE HEX` lines (Appendix A, "Whole values"), which the suite has none of yet.
#[test]
fn whole_values() {
    let rules = std::fs::read(suite().join("schemas/geo.schema.haus")).expect("geo");
    let hex = |s: &str| s.bytes().map(|b| format!("{b:02x}")).collect::<String>();
    let lines = [
        "=LatLng LatLng(38.7, -9.1)",
        "=LatLng LatLng(91, 0)",
        "=BBox BBox(LatLng(0, 0), LatLng(91, 1))",
        "=BBox BBox(LatLng(10, 0), LatLng(0, 1))",
        "=LatLng LatLng(1)",
        "=LatLng LatLng(\"a",
        "=Point Point(1)",
        "=LatLng 4A",
    ];
    let cases: String = lines
        .iter()
        .map(|l| match l.split_once(' ') {
            Some((ty, "4A")) => format!("{ty} 4A\n"),
            Some((ty, v)) => format!("{ty} {}\n", hex(v)),
            None => format!("{l}\n"),
        })
        .collect();
    let lat = hex("the latitude is not between -90 and 90");
    let south = hex("the south edge is north of the north edge");
    let want = format!(
        "00000 load ok\n00000 0 ok\n00000 1 no {lat}\n00000 2 at $[1] {lat}\n00000 3 no {south}\n\
         00000 4 err wrong-payload\n00000 5 err unterminated-string\n00000 6 no {}\n00000 7 err bad-hex\n",
        hex("not a type of these rules")
    );
    assert_eq!(batch::run("00000", &rules, &cases), want);
}
