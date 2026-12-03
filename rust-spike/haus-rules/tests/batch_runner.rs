//! The batch runner of "Differential rule fuzz: batch format", on hand-made cases (tests/batch/).

use std::process::Command;

fn runner(dir: &str, n: &str) -> std::process::Output {
    Command::new(env!("CARGO_BIN_EXE_rule_runner")).args([dir, n]).output().expect("run rule_runner")
}

#[test]
fn hand_made_cases() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/batch");
    let out = runner(dir, "8");
    assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
    let expected = std::fs::read_to_string(format!("{dir}/expected.txt")).unwrap();
    assert_eq!(String::from_utf8(out.stdout).unwrap(), expected);
}

#[test]
fn unreadable_input_fails_after_what_it_could_read() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/batch");
    let out = runner(dir, "9");
    assert!(!out.status.success());
    let expected = std::fs::read_to_string(format!("{dir}/expected.txt")).unwrap();
    assert_eq!(String::from_utf8(out.stdout).unwrap(), expected);
}

#[test]
fn a_panic_skips_only_its_file() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/batch");
    let out = Command::new(env!("CARGO_BIN_EXE_rule_runner"))
        .args([dir, "8"])
        .env("RULE_RUNNER_PANIC_ON", "00002")
        .output()
        .expect("run rule_runner");
    assert!(out.status.success());
    let expected = std::fs::read_to_string(format!("{dir}/expected.txt")).unwrap();
    let without: String = expected.lines().filter(|l| !l.starts_with("00002 ")).map(|l| format!("{l}\n")).collect();
    assert_eq!(String::from_utf8(out.stdout).unwrap(), without);
    let stderr = String::from_utf8(out.stderr).unwrap();
    assert!(stderr.contains("planted panic in 00002") && stderr.contains("00002: panicked"), "{stderr}");
}

#[test]
fn bad_arguments() {
    assert_eq!(runner("x", "y").status.code(), Some(2));
}
