//! The `haus` command, run as a process: fixtures in tests/fixtures, the
//! conformance suite and the repository's examples.

use assert_cmd::cargo::cargo_bin_cmd;
use haus::json::Json;
use predicates::prelude::*;
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Stdio};
use std::sync::mpsc::{self, Receiver};
use std::time::Duration;

/// Schemas the fixtures are checked against with --schema.
const ORDER: &str = "adjacent/order.schema.haus";
const SHAPE: &str = "shapes/shapes.schema.haus#Shape";

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures")
}

fn repo() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

/// `haus` in the fixtures directory, without color settings from the environment.
fn haus() -> assert_cmd::Command {
    let mut cmd = cargo_bin_cmd!("haus");
    cmd.current_dir(fixtures()).env_remove("NO_COLOR");
    cmd
}

/// `haus check --json …`: the exit code and the parsed output.
fn check_json(dir: &Path, args: &[&str]) -> (i32, Json) {
    let out = haus().current_dir(dir).args(["check", "--json"]).args(args).output().unwrap();
    let text = String::from_utf8(out.stdout).unwrap();
    assert_eq!(text.matches('\n').count(), 1, "one line of JSON: {text}");
    (out.status.code().unwrap(), haus::json::parse(&text).unwrap())
}

fn str_of<'a>(json: &'a Json, name: &str) -> &'a str {
    match json.get(name) {
        Some(Json::String(s)) => s,
        other => panic!("{name}: {other:?}"),
    }
}

fn array<'a>(json: &'a Json, name: &str) -> &'a [Json] {
    match json.get(name) {
        Some(Json::Array(items)) => items,
        other => panic!("{name}: {other:?}"),
    }
}

/// The JSON indented, one member per line, for readable snapshots.
fn pretty(json: &Json) -> String {
    fn write(json: &Json, depth: usize, out: &mut String) {
        let pad = |d: usize| "  ".repeat(d);
        let mut items = |open: char, close: char, items: Vec<(Option<&str>, &Json)>| {
            if items.is_empty() {
                out.push(open);
                out.push(close);
                return;
            }
            out.push(open);
            out.push('\n');
            for (i, (name, value)) in items.iter().enumerate() {
                out.push_str(&pad(depth + 1));
                if let Some(name) = name {
                    out.push_str(&haus::json::write(&Json::String((*name).to_owned())).unwrap());
                    out.push_str(": ");
                }
                write(value, depth + 1, out);
                out.push_str(if i + 1 < items.len() { ",\n" } else { "\n" });
            }
            out.push_str(&pad(depth));
            out.push(close);
        };
        match json {
            Json::Array(a) => items('[', ']', a.iter().map(|v| (None, v)).collect()),
            Json::Object(m) => items('{', '}', m.iter().map(|(k, v)| (Some(k.as_str()), v)).collect()),
            scalar => out.push_str(&haus::json::write(scalar).unwrap()),
        }
    }
    let mut out = String::new();
    write(json, 0, &mut out);
    out
}

// ── schema report ───────────────────────────────────────────────

#[test]
fn schema_report_prints_the_cost_of_a_schema() {
    let dir = tempfile::tempdir().unwrap();
    let schema = "type Order = { id: Int, tags?: Array String }\ntype Copy = { ...Order }\n";
    fs::write(dir.path().join("order.schema.haus"), schema).unwrap();
    let run = |file: &str| haus().current_dir(dir.path()).args(["schema", "report", file]).output().unwrap();
    let out = run("order.schema.haus");
    // 32 for each entry: a record, two fields and three names; a record and two copies.
    assert_eq!(String::from_utf8(out.stdout).unwrap(), "cost 288 9 0\ntype ./order#Copy 3 0\ntype ./order#Order 6 0\n");
    assert_eq!((out.status.code(), out.stderr.as_slice()), (Some(0), &[][..]));

    fs::write(dir.path().join("bad.schema.haus"), "type A = Missing\n").unwrap();
    let out = run("bad.schema.haus");
    assert_eq!((out.status.code(), String::from_utf8(out.stdout).unwrap().as_str()), (Some(1), "error unknown-type\n"));
    assert!(String::from_utf8(out.stderr).unwrap().contains("bad.schema.haus:1:10"));
    assert_eq!(run("none.schema.haus").status.code(), Some(2));
}

#[test]
fn check_says_how_many_warnings_it_does_not_show() {
    let dir = tempfile::tempdir().unwrap();
    let types: String = (0..203).map(|i| format!("@since type T{i} = Int\n")).collect();
    fs::write(dir.path().join("x.schema.haus"), types).unwrap();
    let out = haus().current_dir(dir.path()).args(["check", "x.schema.haus"]).output().unwrap();
    let text = String::from_utf8(out.stdout).unwrap();
    assert!(text.contains("note: x.schema.haus: 3 more warnings not shown (after 200)"), "{text}");
    let (code, json) = check_json(dir.path(), &["x.schema.haus"]);
    assert_eq!((code, array(&json, "files")[0].get("warningsNotShown")), (0, Some(&Json::Number(3.into()))));
}

// ── version, help, completions ──────────────────────────────────

#[test]
fn version_names_the_spec_version_of_the_spec_header() {
    let spec = fs::read_to_string(repo().join("spec/README.md")).unwrap();
    let header = spec.lines().next().unwrap();
    let version = header.split_once("— ").unwrap().1;
    let expected = format!("haus {} (spec {version})\n", env!("CARGO_PKG_VERSION"));
    haus().arg("--version").assert().success().stdout(expected);
}

#[test]
fn completions() {
    haus().args(["completions", "bash"]).assert().success().stdout(predicate::str::contains("haus"));
    haus().args(["completions", "zsh"]).assert().success().stdout(predicate::str::contains("#compdef haus"));
    haus().args(["completions", "nosh"]).assert().code(2);
}

#[test]
fn usage_errors_exit_with_2() {
    haus().assert().code(2);
    haus().arg("check").assert().code(2).stderr(predicate::str::contains("<PATH>"));
    haus().arg("fmt").assert().code(2);
    haus().args(["check", "--schema", "x.schema.haus", "--no-schema", "a.haus"]).assert().code(2);
    haus().args(["check", "--max-depth", "257", "adjacent"]).assert().code(2).stderr(predicate::str::contains("256"));
    haus().args(["fmt", "--indent", "17", "fmt"]).assert().code(2);
    haus().args(["fmt", "--indent", "-1", "fmt"]).assert().code(2);
    haus().args(["fmt", "--width", "-1", "fmt"]).assert().code(2);
    haus().args(["fmt", "--layout", "fancy", "fmt"]).assert().code(2);
    haus().args(["fmt", "--style", "fancy", "fmt"]).assert().code(2);
}

// ── check ────────────────────────────────────────────────────────

#[test]
fn check_a_valid_file_against_the_schema_next_to_it() {
    haus().args(["check", "adjacent/order.haus"]).assert().success().stdout("Checked 1 file: no problems.\n");
    let (code, json) = check_json(&fixtures(), &["adjacent/order.haus"]);
    assert_eq!(code, 0);
    let file = &array(&json, "files")[0];
    assert_eq!(str_of(file, "schema"), "adjacent/order.schema.haus#Root");
}

/// The schema next to a data file is found by its name, not given: a link
/// there is not followed, so a repository can't make the checker print lines
/// of another file (its excerpts quote the schema's text).
#[cfg(unix)]
#[test]
fn a_linked_schema_next_to_the_data_is_not_followed() {
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("secret.txt"), "TOKEN=hunter2\n").unwrap();
    fs::create_dir(dir.path().join("repo")).unwrap();
    fs::write(dir.path().join("repo/x.haus"), "1\n").unwrap();
    std::os::unix::fs::symlink("../secret.txt", dir.path().join("repo/x.schema.haus")).unwrap();
    let out = haus().current_dir(dir.path()).args(["check", "repo/x.haus"]).output().unwrap();
    let text = format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr));
    assert!(out.status.success() && !text.contains("hunter2"), "{text}");
    // Given by name, a linked schema is the user's choice and is read.
    let out = haus()
        .current_dir(dir.path())
        .args(["check", "--schema", "repo/x.schema.haus", "repo/x.haus"])
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(1), "{}", String::from_utf8_lossy(&out.stderr));
}

#[test]
fn check_invalid_data_json() {
    let (code, json) = check_json(&fixtures(), &["--schema", ORDER, "adjacent/order-bad.haus"]);
    assert_eq!(code, 1);
    insta::assert_snapshot!(pretty(&json));
}

#[test]
fn check_invalid_data_text() {
    let out = haus()
        .args(["check", "--schema", ORDER, "adjacent/order-bad.haus"])
        .assert()
        .code(1)
        .get_output()
        .stdout
        .clone();
    insta::assert_snapshot!(String::from_utf8(out).unwrap());
}

#[test]
fn check_syntax_error_text() {
    let out = haus().args(["check", "syntax/payload-newline.haus"]).assert().code(1).get_output().stdout.clone();
    insta::assert_snapshot!(String::from_utf8(out).unwrap());
}

#[test]
fn check_with_the_schema_given() {
    haus().args(["check", "--schema", SHAPE, "shapes/circle.haus"]).assert().success();
    let (code, json) = check_json(&fixtures(), &["--schema", SHAPE, "shapes/triangle.haus"]);
    assert_eq!(code, 1);
    let file = &array(&json, "files")[0];
    assert_eq!(str_of(file, "schema"), "shapes/shapes.schema.haus#Shape");
    let d = &array(file, "diagnostics")[0];
    assert_eq!(str_of(d, "code"), "unknown-tag");
    assert_eq!(str_of(d, "path"), "$");
    // Without --schema, a file with no schema next to it is checked for syntax only.
    haus().args(["check", "shapes/triangle.haus"]).assert().success();
}

#[test]
fn check_marks_deprecated_fields_and_tags_at_their_values() {
    // Spec §14: at the field's value or the tagged value, as `unlisted-field` is.
    let dir = tempfile::tempdir().unwrap();
    let schema = "type Shape = < Circle { r: Float64 } | @deprecated Square { side: Float64 } >\n\
                  type Line = { @deprecated(\"use amount\") count?: Int, shape?: Shape }\n\
                  type Root = { lines: Array Line }\n";
    fs::write(dir.path().join("order.schema.haus"), schema).unwrap();
    fs::write(dir.path().join("order.haus"), "{ lines: [{ count: 1 }, { shape: Square { side: 1 } }] }\n").unwrap();
    let (code, json) = check_json(dir.path(), &["--schema", "order.schema.haus#Root", "order.haus"]);
    assert_eq!(code, 0);
    let file = &array(&json, "files")[0];
    let found: Vec<(&str, &str)> =
        array(file, "diagnostics").iter().map(|d| (str_of(d, "code"), str_of(d, "path"))).collect();
    assert_eq!(found, [("deprecated", "$.lines[0].count"), ("deprecated", "$.lines[1].shape")]);
}

#[test]
fn a_schema_without_the_type_given() {
    let (code, json) =
        check_json(&fixtures(), &["--schema", "shapes/shapes.schema.haus#Polygon", "shapes/circle.haus"]);
    assert_eq!(code, 1);
    let file = &array(&json, "files")[0];
    assert_eq!(str_of(file, "schema"), "shapes/shapes.schema.haus#Polygon");
    let d = &array(file, "diagnostics")[0];
    assert_eq!(str_of(d, "code"), "unknown-type");
    assert_eq!(str_of(d, "message"), "the schema shapes/shapes.schema.haus has no type Polygon");
    assert!(d.get("line").is_none(), "{d:?}");
}

#[test]
fn check_with_schema_option_overrides() {
    haus().args(["check", "--schema", SHAPE, "-"]).write_stdin("Square { side: 2.0 }").assert().success();
    haus()
        .args(["check", "--schema", SHAPE, "-"])
        .write_stdin("Square { side: \"2\" }")
        .assert()
        .code(1)
        .stdout(predicate::str::contains("error[type-mismatch]").and(predicate::str::contains("<stdin>:1:16")));
    // It wins over the file next to the data.
    haus().args(["check", "--schema", SHAPE, "adjacent/order.haus"]).assert().code(1);
    haus().args(["check", "--schema", "nowhere.schema.haus", "adjacent"]).assert().code(2);
}

#[test]
fn check_syntax_only() {
    // Not even the broken schema next to badschema/data.haus is read.
    haus().args(["check", "--no-schema", "badschema/data.haus"]).assert().success();
    haus().args(["check", "--no-schema", "syntax/null.haus"]).assert().code(1);
}

/// The (severity, code, path) of each diagnostic of the first file.
fn found(json: &Json) -> Vec<(String, String, String)> {
    let path = |d: &Json| d.get("path").map(|_| str_of(d, "path").to_owned()).unwrap_or_default();
    array(&array(json, "files")[0], "diagnostics")
        .iter()
        .map(|d| (str_of(d, "severity").to_owned(), str_of(d, "code").to_owned(), path(d)))
        .collect()
}

#[test]
fn check_reports_every_error_or_the_first() {
    // Spec §14, "Every error": by default every error; --first stops at the first, with the hints before it.
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("x.schema.haus"), "type Root = { a: Int, b: Int, c: Int }\n").unwrap();
    fs::write(dir.path().join("x.haus"), "{ zz: 1, a: \"x\", b: \"y\", c: \"z\" }\n").unwrap();
    let (code, all) = check_json(dir.path(), &["x.haus"]);
    assert_eq!(code, 1);
    let row = |s: &str, c: &str, p: &str| (s.to_owned(), c.to_owned(), p.to_owned());
    let mut every = found(&all);
    every.sort();
    assert_eq!(
        every,
        [
            row("error", "type-mismatch", "$.a"),
            row("error", "type-mismatch", "$.b"),
            row("error", "type-mismatch", "$.c"),
            row("hint", "unlisted-field", "$.zz"),
        ]
    );
    assert!(array(&all, "files")[0].get("stopped").is_none());
    let (code, first) = check_json(dir.path(), &["--first", "x.haus"]);
    assert_eq!(code, 1);
    let first = found(&first);
    assert_eq!(first.iter().filter(|(s, _, _)| s == "error").count(), 1, "{first:?}");
    assert!(first.iter().all(|d| every.contains(d)), "{first:?}");
    // On standard input, --first ends the checks of a stream at its first error.
    let stream = "type Events = Stream { n: Int }\n";
    fs::write(dir.path().join("e.schema.haus"), stream).unwrap();
    let out = haus()
        .current_dir(dir.path())
        .args(["check", "--first", "--schema", "e.schema.haus#Events", "-"])
        .write_stdin("{ n: \"a\" },\n{ n: \"b\" },\n")
        .assert()
        .code(1)
        .get_output()
        .stdout
        .clone();
    assert!(String::from_utf8(out).unwrap().ends_with("Checked 1 file: 1 error.\n"));
}

#[test]
fn check_says_when_it_stopped_at_the_cap() {
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("x.schema.haus"), "type Root = Array Int\n").unwrap();
    fs::write(dir.path().join("x.haus"), format!("[{}]\n", vec!["\"x\""; 250].join(", "))).unwrap();
    let (code, json) = check_json(dir.path(), &["x.haus"]);
    assert_eq!(code, 1);
    let file = &array(&json, "files")[0];
    assert_eq!(array(file, "diagnostics").len(), 200);
    assert_eq!(file.get("stopped"), Some(&Json::Bool(true)));
    haus()
        .current_dir(dir.path())
        .args(["check", "x.haus"])
        .assert()
        .code(1)
        .stdout(predicate::str::contains("note: x.haus: stopped after 200 errors; there may be more"));
    // The examples of a schema file's rules, too (rules.md §10).
    let schema = format!(
        "type T = closed < T Int32 >\n  by \"x\"\n  where T(n): n > 0\n  ok T(1)\n{}",
        "  bad T(1)\n".repeat(250)
    );
    fs::write(dir.path().join("many.schema.haus"), schema).unwrap();
    let (code, json) = check_json(dir.path(), &["many.schema.haus"]);
    let file = &array(&json, "files")[0];
    assert_eq!((code, array(file, "diagnostics").len()), (1, 200));
    assert_eq!(file.get("stopped"), Some(&Json::Bool(true)));
    // On standard input, the cap is one for the whole stream, not one per value.
    fs::write(dir.path().join("e.schema.haus"), "type Events = Stream { n: Int, m: Int }\n").unwrap();
    let out = haus()
        .current_dir(dir.path())
        .args(["check", "--schema", "e.schema.haus#Events", "-"])
        .write_stdin("{ n: \"a\", m: \"b\" },\n".repeat(150))
        .assert()
        .code(1)
        .get_output()
        .stdout
        .clone();
    let out = String::from_utf8(out).unwrap();
    assert!(out.contains("note: <stdin>:100: stopped after 200 errors; there may be more"), "{out}");
    assert!(out.ends_with("Checked 1 file: 200 errors.\n"), "{out}");
}

/// Hints are capped as errors are, on their own (spec §14,
/// schema.check.hints-cap), and the output says how many it left out; shown
/// paths cut each key at 40 characters, and an excerpt shows at most 80
/// characters of its line (schema.check.shown-paths, shown-excerpt).
#[test]
fn check_caps_hints_and_cuts_what_it_shows() {
    let dir = tempfile::tempdir().unwrap();
    // 5000 unlisted fields on one line of about 39,000 characters.
    fs::write(dir.path().join("x.schema.haus"), "type Root = { id: Int }\n").unwrap();
    let fields: Vec<String> = (1..=5000).map(|i| format!("a{i}: 1")).collect();
    fs::write(dir.path().join("x.haus"), format!("{{ id: 1, {} }}\n", fields.join(", "))).unwrap();
    let (code, json) = check_json(dir.path(), &["x.haus"]);
    assert_eq!(code, 0);
    let file = &array(&json, "files")[0];
    assert_eq!(array(file, "diagnostics").len(), 200);
    let left_out = file.get("hintsNotShown").map(|n| haus::json::write(n).unwrap());
    assert_eq!(left_out.as_deref(), Some("4800"));
    assert_eq!(file.get("stopped"), None, "hints don't stop the check");
    let out = haus().current_dir(dir.path()).args(["check", "x.haus"]).assert().code(0).get_output().stdout.clone();
    let out = String::from_utf8(out).unwrap();
    assert!(out.contains("note: x.haus: 4800 more hints not shown (after 200)"), "{out}");
    assert!(out.ends_with("Checked 1 file: 5000 hints.\n"), "{out}");
    // Each excerpt line is a window of the source line, never all of it.
    let widest = out.lines().filter(|l| l.starts_with("1 | ")).map(|l| l.chars().count() - 4).max().unwrap();
    assert!(widest <= 80, "an excerpt of {widest} characters");
    assert!(out.contains('…'), "a cut is marked");

    // A key of 41 characters is cut where a path is shown; the message cuts it too.
    let key = "k".repeat(41);
    fs::write(dir.path().join("y.schema.haus"), "type Root = Map { id: Int }\n").unwrap();
    fs::write(dir.path().join("y.haus"), format!("{{ {key}: {{ id: \"x\" }} }}\n")).unwrap();
    let (code, json) = check_json(dir.path(), &["y.haus"]);
    assert_eq!(code, 1);
    let issue = &array(&array(&json, "files")[0], "diagnostics")[0];
    assert_eq!(str_of(issue, "path"), format!("$[\"{}…\"].id", "k".repeat(39)));
}

#[test]
fn check_reads_a_stream_item_by_item_up_to_its_syntax_error() {
    // Spec §14: the items' errors before a syntax error are reported, then the syntax error.
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("x.schema.haus"), "type Root = Stream String\n").unwrap();
    fs::write(dir.path().join("x.haus"), "1,\n\"ok\",\n\"ok\" \"oops\"\n").unwrap();
    let (code, json) = check_json(dir.path(), &["x.haus"]);
    assert_eq!(code, 1);
    let mut all = found(&json);
    all.sort();
    let codes: Vec<&str> = all.iter().map(|(_, c, _)| c.as_str()).collect();
    assert_eq!(codes, ["missing-comma", "type-mismatch"], "{all:?}");
    let (_, first) = check_json(dir.path(), &["--first", "x.haus"]);
    let first = found(&first);
    assert_eq!(first.iter().map(|(_, c, _)| c.as_str()).collect::<Vec<_>>(), ["type-mismatch"], "{first:?}");
    // A document with a syntax error has that one error.
    fs::write(dir.path().join("x.schema.haus"), "type Root = Array String\n").unwrap();
    fs::write(dir.path().join("x.haus"), "[1, \"ok\" \"oops\"]\n").unwrap();
    let (_, json) = check_json(dir.path(), &["x.haus"]);
    assert_eq!(found(&json).iter().map(|(_, c, _)| c.as_str()).collect::<Vec<_>>(), ["missing-comma"]);
    // Invalid UTF-8 in a stream is an error of the item it is in: after the items before it.
    fs::write(dir.path().join("x.schema.haus"), "type Root = Stream String\n").unwrap();
    fs::write(dir.path().join("x.haus"), b"1,\n\"ok\",\n\"\xff\"\n").unwrap();
    let (_, json) = check_json(dir.path(), &["x.haus"]);
    let mut all = found(&json);
    all.sort();
    assert_eq!(all.iter().map(|(_, c, _)| c.as_str()).collect::<Vec<_>>(), ["invalid-utf8", "type-mismatch"]);
    // A document's invalid UTF-8 is its one error.
    fs::write(dir.path().join("x.schema.haus"), "type Root = Array String\n").unwrap();
    fs::write(dir.path().join("x.haus"), b"[1, \"\xff\"]\n").unwrap();
    let (_, json) = check_json(dir.path(), &["x.haus"]);
    assert_eq!(found(&json).iter().map(|(_, c, _)| c.as_str()).collect::<Vec<_>>(), ["invalid-utf8"]);
}

#[test]
fn check_checks_every_rule_and_runs_the_examples() {
    // packages.md §2, §6: the official packages are built in, and every
    // package's rules, in its schema, are checked; rules.md §10: `haus
    // check` runs a schema file's examples.
    let dir = tempfile::tempdir().unwrap();
    let write = |path: &str, text: &str| {
        let path = dir.path().join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, text).unwrap();
    };
    write("vendor/codes/package.haus", "{ name: \"@acme/codes\", version: \"1.0.0\" }");
    write(
        "vendor/codes/schema.haus",
        "type Code = < >\n  by \"three capital letters\"\n  where tag is upper*3\n  ok ABC\n  bad Abc\n",
    );
    let schema = "import @haus-fmt/money (Money)\nimport @haus-fmt/geo (LatLng)\nimport @acme/codes (Code)\n\
                  type Root = { total: Money, at: LatLng, code: Code }\n";
    write("x.schema.haus", schema);
    let packages = ["--package", "vendor/codes"];
    let (code, json) = check_json(dir.path(), &[&packages[..], &["x.schema.haus"]].concat());
    assert_eq!((code, found(&json)), (0, vec![]), "{json:?}");
    write("x.haus", "{ total: Money(1, EUR), at: LatLng(1, 2), code: ABC }\n");
    let (code, json) = check_json(dir.path(), &[&packages[..], &["x.haus"]].concat());
    assert_eq!((code, found(&json)), (0, vec![]));
    write("x.haus", "{ total: Money(1, Bitcoin), at: LatLng(91, 2), code: Abc }\n");
    let (code, json) = check_json(dir.path(), &[&packages[..], &["x.haus"]].concat());
    let codes: Vec<String> = found(&json).into_iter().map(|(_, c, _)| c).collect();
    assert_eq!((code, codes), (1, vec!["rule-rejected".to_owned(); 3]));
    // The JSON form names the type (spec §17), and no rule.
    let diagnostics = array(&array(&json, "files")[0], "diagnostics");
    let rejected: Vec<(&str, &str)> = diagnostics.iter().map(|d| (str_of(d, "path"), str_of(d, "type"))).collect();
    assert_eq!(
        rejected,
        [
            ("$.total[1]", "@haus-fmt/money@1#Currency"),
            ("$.at", "@haus-fmt/geo@1#LatLng"),
            ("$.code", "@acme/codes@1#Code")
        ]
    );
    assert!(diagnostics.iter().all(|d| d.get("rule").is_none()), "{diagnostics:?}");
}

#[test]
fn check_reports_an_example_that_doesnt_hold() {
    // rules.md §10: an ok example that doesn't decode, a bad one its rule
    // accepts, a bad one that fails otherwise: rule-example, at the example.
    let dir = tempfile::tempdir().unwrap();
    let schema = "type Code = < >\n  by \"three capital letters\"\n  where tag is upper*3\n  ok ABC\n  ok Abc\n  bad ABD\n\
                  type Named = closed < Named String Code >\n  by \"named\"\n  where Named(s, _): len(s) > 0\n  \
                  ok Named(\"a\", ABC)\n  bad Named(\"\", ABC)\n  bad Named(\"a\", Abc)\n";
    fs::write(dir.path().join("x.schema.haus"), schema).unwrap();
    let (code, json) = check_json(dir.path(), &["x.schema.haus"]);
    assert_eq!(code, 1, "{json:?}");
    let number = |d: &Json, key: &str| match d.get(key) {
        Some(Json::Number(n)) => n.to_string(),
        other => panic!("{key}: {other:?}"),
    };
    let found: Vec<(String, String, String)> = array(&array(&json, "files")[0], "diagnostics")
        .iter()
        .map(|d| {
            (
                format!("{}:{}", number(d, "line"), number(d, "column")),
                str_of(d, "code").into(),
                str_of(d, "message").into(),
            )
        })
        .collect();
    let shown: Vec<(&str, &str)> = found.iter().map(|(at, code, _)| (at.as_str(), code.as_str())).collect();
    assert_eq!(shown, [("5:3", "rule-example"), ("6:3", "rule-example"), ("12:3", "rule-example")], "{found:?}");
    assert!(found[0].2.contains("the ok example of Code"), "{found:?}");
    assert!(found[1].2.contains("its rule accepts it"), "{found:?}");
    assert!(found[2].2.contains("otherwise than by its rule"), "{found:?}");
    // A data file checked against it: its examples are the schema file's business.
    fs::write(dir.path().join("x.schema.haus"), schema.replace("type Code", "type Root = Code\ntype Code")).unwrap();
    fs::write(dir.path().join("x.haus"), "ABC\n").unwrap();
    assert_eq!(check_json(dir.path(), &["x.haus"]).0, 0);
}

#[test]
fn check_points_the_former_uuid_package_to_std_uuid() {
    // Spec §13.2, prelude.std.uuid-moved.
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("x.schema.haus"), "import @haus-fmt/uuid (Uuid)\ntype Root = Uuid\n").unwrap();
    let (code, json) = check_json(dir.path(), &["x.schema.haus"]);
    assert_eq!(code, 1);
    let d = &array(&array(&json, "files")[0], "diagnostics")[0];
    assert_eq!(str_of(d, "code"), "import-not-found");
    assert!(str_of(d, "message").contains("std/uuid") && str_of(d, "hint").contains("import std/uuid (Uuid)"), "{d:?}");
    // std/uuid itself, with its rule.
    fs::write(dir.path().join("x.schema.haus"), "import std/uuid (Uuid)\ntype Root = Uuid\n").unwrap();
    fs::write(dir.path().join("x.haus"), "Uuid(\"0190C7A8-5B6E-7D3F-9A41-6C2E8F1B0D57\")\n").unwrap();
    let (code, json) = check_json(dir.path(), &["x.haus"]);
    let d = &array(&array(&json, "files")[0], "diagnostics")[0];
    assert_eq!((code, str_of(d, "code"), str_of(d, "type")), (1, "rule-rejected", "std/uuid#Uuid"));
}

#[test]
fn check_a_schema_file_shows_its_warnings() {
    let (code, json) = check_json(&fixtures(), &["schemas/old.schema.haus"]);
    assert_eq!(code, 0, "warnings don't fail");
    insta::assert_snapshot!(pretty(&json));
}

#[test]
fn a_case_without_a_json_form_is_a_warning() {
    // Spec §16.3: the schema is valid, so the check passes; the case is pointed out.
    let dir = tempfile::tempdir().unwrap();
    let schema = "type R = { _args: Int }\ntype Shape = < Circle { r: Float64, _tag: String } | Named R | Square >\n";
    fs::write(dir.path().join("x.schema.haus"), schema).unwrap();
    let (code, json) = check_json(dir.path(), &["x.schema.haus"]);
    assert_eq!(code, 0, "warnings don't fail: {json:?}");
    let found: Vec<(&str, &str, &str)> = array(&array(&json, "files")[0], "diagnostics")
        .iter()
        .map(|d| (str_of(d, "severity"), str_of(d, "code"), str_of(d, "message")))
        .collect();
    assert_eq!(
        found,
        [
            ("warning", "no-json-form", "Circle has a field named _tag, so it has no schema-based JSON form"),
            ("warning", "no-json-form", "Named has a field named _args, so it has no schema-based JSON form"),
        ]
    );
    let text = predicate::str::contains("warning[no-json-form]: Circle has a field named _tag");
    haus().current_dir(dir.path()).args(["check", "x.schema.haus"]).assert().success().stdout(text);
}

#[test]
fn a_broken_schema_is_reported_for_its_data_files_too() {
    let (code, json) = check_json(&fixtures(), &["badschema"]);
    assert_eq!(code, 1);
    let files = array(&json, "files");
    let paths: Vec<&str> = files.iter().map(|f| str_of(f, "path")).collect();
    assert_eq!(paths, ["badschema/data.haus", "badschema/data.schema.haus"]);
    let in_data = &array(&files[0], "diagnostics")[0];
    assert_eq!(str_of(in_data, "file"), "badschema/data.schema.haus");
    assert_eq!(str_of(in_data, "code"), "unknown-type");
    assert_eq!(str_of(&array(&files[1], "diagnostics")[0], "code"), "unknown-type");
}

#[test]
fn check_stdin() {
    let (code, json) = {
        let out = haus().args(["check", "--json", "-"]).write_stdin("{ a: 1 }\n{ b: 2 }").output().unwrap();
        (out.status.code().unwrap(), haus::json::parse(&String::from_utf8(out.stdout).unwrap()).unwrap())
    };
    assert_eq!(code, 1);
    let file = &array(&json, "files")[0];
    assert_eq!(str_of(file, "path"), "<stdin>");
    assert_eq!(str_of(&array(file, "diagnostics")[0], "code"), "missing-comma");
    haus().args(["check", "-"]).write_stdin("{ a: 1 },\n{ b: 2 },\n").assert().success();
    haus()
        .args(["check", "-"])
        .write_stdin("Circle\n  { r: 1 }")
        .assert()
        .code(1)
        .stdout(predicate::str::contains("error[payload-newline]"));
}

#[test]
fn invalid_utf8() {
    haus()
        .args(["check", "-"])
        .write_stdin(&b"\"ab\xff\""[..])
        .assert()
        .code(1)
        .stdout(predicate::str::contains("error[invalid-utf8]"));
}

#[test]
fn directories_respect_gitignore_and_skip_other_files() {
    let dir = tempfile::tempdir().unwrap();
    let write = |path: &str, text: &str| {
        let path = dir.path().join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, text).unwrap();
    };
    write(".gitignore", "ignored/\n");
    write("a.haus", "{ a: 1 }\n");
    write("a.schema.haus", "type Root = { a: Int }\n");
    write("sub/b.haus", "[1, 2]\n");
    write("notes.txt", "not haus {\n");
    write("ignored/bad.haus", "{ broken\n");
    write(".hidden/bad.haus", "{ broken\n");
    let (code, json) = check_json(dir.path(), &["."]);
    assert_eq!(code, 0, "{json:?}");
    let files = array(&json, "files");
    let listed: Vec<(&str, &str)> = files.iter().map(|f| (str_of(f, "path"), str_of(f, "kind"))).collect();
    assert_eq!(listed, [("./a.haus", "data"), ("./a.schema.haus", "schema"), ("./sub/b.haus", "data")]);
    assert_eq!(str_of(&files[0], "schema"), "./a.schema.haus#Root");
    // A file named explicitly is checked whatever its name, and once.
    let (code, json) = check_json(dir.path(), &["ignored/bad.haus", "ignored/bad.haus"]);
    assert_eq!((code, array(&json, "files").len()), (1, 1));
}

#[cfg(unix)]
#[test]
fn packages_and_their_files() {
    let dir = tempfile::tempdir().unwrap();
    let write = |path: &str, text: &str| {
        let path = dir.path().join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, text).unwrap();
    };
    let manifest = |name: &str| format!("{{ name: \"{name}\", version: \"1.2.0\" }}");
    write("secret/creds.txt", "API_TOKEN=hunter2");
    write("secret/creds.schema.haus", "API_TOKEN=hunter2");
    // A package that works: app → @acme/orders (given in a folder) → @haus-fmt/money (built in).
    write("vendor/orders/package.haus", &manifest("@acme/orders"));
    write("vendor/orders/schema.haus", "import @haus-fmt/money@1 (Money)\ntype Order = { total: Money }");
    write("app/order.schema.haus", "import @acme/orders (Order)\ntype Root = Order");
    write("app/order.haus", "{ total: Money(19.99, EUR) }");
    let (code, json) = check_json(dir.path(), &["--packages", "vendor", "app"]);
    assert_eq!(code, 0, "{}", pretty(&json));
    // An official package can't be replaced: a copy that differs is a duplicate (packages.md §3).
    write("copies/money/package.haus", &manifest("@haus-fmt/money"));
    write("copies/money/schema.haus", "type Money = closed < Money Decimal String >");
    let (code, json) = check_json(dir.path(), &["--packages", "copies", "--packages", "vendor", "app"]);
    assert_eq!(code, 2, "{}", pretty(&json));
    assert!(pretty(&json).contains("duplicate-package"), "{}", pretty(&json));
    // A package's schema.haus is a schema file.
    let (code, json) = check_json(dir.path(), &["--packages", "vendor", "vendor/orders"]);
    assert_eq!(code, 0, "{}", pretty(&json));
    let kinds: Vec<&str> = array(&json, "files").iter().map(|f| str_of(f, "kind")).collect();
    assert_eq!(kinds, ["data", "schema"], "package.haus, schema.haus");
    // node_modules is never read (spec §13.3: only the npm ecosystem looks there).
    write("app/package.json", r#"{ "name": "app", "dependencies": { "@acme/orders": "*" } }"#);
    write("app/node_modules/@acme/orders/package.haus", &manifest("@acme/orders"));
    write("app/node_modules/@acme/orders/schema.haus", "type Order = Int");
    let (code, json) = check_json(dir.path(), &["app/order.schema.haus"]);
    assert_eq!(code, 1, "{}", pretty(&json));
    assert_eq!(str_of(&array(&array(&json, "files")[0], "diagnostics")[0], "code"), "import-not-found");
    // Packages that read files outside themselves, each imported by an app schema.
    let evil = [
        ("link", "", Some("secret/creds.schema.haus")),
        ("import", "import ../../../../secret/creds (T)\ntype U = T", None),
        ("near", "import ./near (T)\ntype U = T", None),
    ];
    for (name, schema, link) in evil {
        let package = format!("evil/{name}");
        write(&format!("{package}/package.haus"), &manifest(&format!("@evil/{name}")));
        write(&format!("{package}/near.schema.haus"), "type T = Int");
        match link {
            Some(target) => {
                std::os::unix::fs::symlink(dir.path().join(target), dir.path().join(&package).join("schema.haus"))
                    .unwrap()
            }
            None => write(&format!("{package}/schema.haus"), schema),
        }
        write(&format!("app/{name}.schema.haus"), &format!("import @evil/{name} (T)\ntype Root = T"));
        let (code, json) = check_json(dir.path(), &["--packages", "evil", &format!("app/{name}.schema.haus")]);
        assert_eq!(code, 1, "{name}");
        let diagnostic = &array(&array(&json, "files")[0], "diagnostics")[0];
        assert_eq!(str_of(diagnostic, "code"), "package-path", "{name}: {}", pretty(&json));
        assert!(!pretty(&json).contains("API_TOKEN"), "{name}: {}", pretty(&json));
    }
    // An app file that imports a file inside a package directory.
    write("app/into.schema.haus", "import ./vendored/x/near (T)\ntype Root = T");
    write("app/vendored/x/package.haus", &manifest("@evil/x"));
    write("app/vendored/x/near.schema.haus", "type T = Int");
    let (code, json) = check_json(dir.path(), &["app/into.schema.haus"]);
    assert_eq!(code, 1);
    assert_eq!(str_of(&array(&array(&json, "files")[0], "diagnostics")[0], "code"), "package-path");
    // A relative import stays inside the root: the directory of the schema file.
    write("app/up.schema.haus", "import ../secret/creds (T)\ntype Root = T");
    let (code, json) = check_json(dir.path(), &["app/up.schema.haus"]);
    assert_eq!(code, 1);
    assert_eq!(str_of(&array(&array(&json, "files")[0], "diagnostics")[0], "code"), "import-outside-root");
    assert!(!pretty(&json).contains("API_TOKEN"), "{}", pretty(&json));
}

#[cfg(unix)]
#[test]
fn packages_given_with_flags() {
    let dir = tempfile::tempdir().unwrap();
    let write = |path: &str, text: &str| {
        let path = dir.path().join(path);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, text).unwrap();
    };
    let manifest = |name: &str, version: &str| format!("{{ name: \"{name}\", version: \"{version}\" }}");
    // The manifests name the packages, not the directories.
    write("vendor/money-v1/package.haus", &manifest("@acme/money", "1.2.0"));
    write("vendor/money-v1/schema.haus", "type Money = { amount: Decimal }");
    write("lib/geo/package.haus", &manifest("@acme/geo", "1.0.0"));
    write("lib/geo/schema.haus", "type LatLng = { lat: Float64, lng: Float64 }");
    write("lib/README.md", "not a package: no package.haus");
    write(
        "app/order.schema.haus",
        "import @acme/money@1 (Money)\nimport @acme/geo@1 (LatLng)\ntype Root = { total: Money, at: LatLng }",
    );
    write("app/order.haus", "{ total: { amount: 1.5 }, at: { lat: 1.0, lng: 2.0 } }");
    write("app/package.json", r#"{ "name": "app", "dependencies": { "@acme/money": "*", "@acme/geo": "*" } }"#);
    let first_code = |json: &Json| str_of(&array(&array(json, "files")[0], "diagnostics")[0], "code").to_owned();

    // Not given.
    let (code, json) = check_json(dir.path(), &["app/order.haus"]);
    assert_eq!((code, first_code(&json)), (1, "import-not-found".into()), "{}", pretty(&json));
    // --package DIR and --packages FOLDER, also as NAME=DIR.
    for money in ["vendor/money-v1", "@acme/money=vendor/money-v1"] {
        let (code, json) = check_json(dir.path(), &["--package", money, "--packages", "lib", "app"]);
        assert_eq!(code, 0, "{}", pretty(&json));
        assert_eq!(array(&json, "files").len(), 2);
    }
    // node_modules is never read, even when the app's package.json declares the package.
    write("app/node_modules/@acme/money/package.haus", &manifest("@acme/money", "1.9.0"));
    write("app/node_modules/@acme/money/schema.haus", "type Money = Int");
    let (code, json) = check_json(dir.path(), &["--packages", "lib", "app/order.haus"]);
    assert_eq!((code, first_code(&json)), (1, "import-not-found".into()), "{}", pretty(&json));
    let (code, json) = check_json(dir.path(), &["--package", "vendor/money-v1", "--packages", "lib", "app/order.haus"]);
    assert_eq!(code, 0, "{}", pretty(&json));

    // Packages that can't be used: nothing is checked (exit code 2).
    write("bad/package.haus", &manifest("@Acme/Bad", "1.0.0"));
    write("bad/schema.haus", "type Bad = Int");
    let failures = [
        (
            vec!["--package", "@acme/cash=vendor/money-v1"],
            "import-not-found",
            "names the package @acme/money, not @acme/cash",
        ),
        (vec!["--package", "bad"], "package-manifest", "\"@Acme/Bad\" is not a package name"),
        (vec!["--package", "nowhere"], "import-not-found", "--package nowhere"),
        (vec!["--packages", "nowhere"], "import-not-found", "--packages nowhere"),
        (vec!["--package", "lib"], "import-not-found", "is not a schema package"),
        (
            vec!["--package", "vendor/money-v1", "--package", "app/node_modules/@acme/money"],
            "duplicate-package",
            "1.2.0",
        ),
    ];
    for (args, want, says) in failures {
        let (code, json) = check_json(dir.path(), &[args.as_slice(), &["app/order.haus"]].concat());
        let error = json.get("error").unwrap_or_else(|| panic!("{args:?}: {}", pretty(&json)));
        assert_eq!((code, str_of(error, "code")), (2, want), "{args:?}: {}", pretty(&json));
        assert!(str_of(error, "message").contains(says), "{args:?}: {}", pretty(&json));
    }
    // A package in a folder whose manifest is invalid is left out; an import
    // that isn't found names it.
    let (code, json) = check_json(dir.path(), &["--packages", ".", "app/order.haus"]);
    assert_eq!((code, first_code(&json)), (1, "import-not-found".into()), "{}", pretty(&json));
    assert!(pretty(&json).contains("bad (") && pretty(&json).contains("is not a package name"), "{}", pretty(&json));
    haus()
        .current_dir(dir.path())
        .args(["check", "--package", "bad", "app/order.haus"])
        .assert()
        .code(2)
        .stdout("")
        .stderr(predicate::str::starts_with("error: --package bad: "));
}

#[test]
fn io_errors_exit_with_2_and_are_reported() {
    let (code, json) = check_json(&fixtures(), &["adjacent/order.haus", "nowhere.haus"]);
    assert_eq!(code, 2);
    let missing = &array(&json, "files")[1];
    assert_eq!(str_of(missing, "path"), "nowhere.haus");
    assert!(missing.get("error").is_some());
    assert_eq!(missing.get("ok"), Some(&Json::Bool(false)));
    // Invalid data elsewhere doesn't lower it.
    haus().args(["check", "syntax/null.haus", "nowhere.haus"]).assert().code(2);
}

#[test]
fn json_output_even_when_nothing_can_be_checked() {
    // A --schema that doesn't exist: the document, with the reason in `error`, and exit code 2.
    let (code, json) = check_json(&fixtures(), &["--schema", "missing.schema.haus", "adjacent/order.haus"]);
    assert_eq!(code, 2);
    insta::assert_snapshot!(pretty(&json));
    haus()
        .args(["check", "--json", "--schema", "missing.schema.haus#Order", "-"])
        .write_stdin("{}")
        .assert()
        .code(2)
        .stderr("");
    // Without --json, the reason goes to standard error.
    haus()
        .args(["check", "--schema", "missing.schema.haus", "adjacent/order.haus"])
        .assert()
        .code(2)
        .stdout("")
        .stderr("error: --schema missing.schema.haus: no such file\n");
}

#[test]
fn wrong_payload_hints_name_the_case() {
    let out = haus().args(["check", "--json", "--schema", SHAPE, "-"]).write_stdin("Circle(1.5)").output().unwrap();
    let json = haus::json::parse(&String::from_utf8(out.stdout).unwrap()).unwrap();
    let d = &array(&array(&json, "files")[0], "diagnostics")[0];
    assert_eq!(str_of(d, "code"), "wrong-payload");
    assert_eq!(str_of(d, "path"), "$");
    assert_eq!(str_of(d, "hint"), "Circle takes one argument, a record { r: Float64 }: write `Circle { … }`.");
}

#[test]
fn limits() {
    haus()
        .args(["check", "--max-depth", "1", "-"])
        .write_stdin("[[1]]")
        .assert()
        .code(1)
        .stdout(predicate::str::contains("nesting-too-deep"));
    haus().args(["check", "--max-number-length", "3", "-"]).write_stdin("1234").assert().code(1);
    haus().args(["check", "--max-depth", "256", "-"]).write_stdin("[[1]]").assert().success();
}

#[test]
fn colors() {
    let esc = predicate::str::contains("\u{1b}[");
    // Not a terminal: no colors, unless asked for.
    haus().args(["check", "syntax/null.haus"]).assert().code(1).stdout(esc.clone().not());
    haus()
        .args(["check", "--color", "auto", "syntax/null.haus"])
        .env("NO_COLOR", "1")
        .assert()
        .stdout(esc.clone().not());
    haus().args(["check", "--color", "never", "syntax/null.haus"]).assert().stdout(esc.clone().not());
    haus().args(["check", "--color", "always", "syntax/null.haus"]).assert().stdout(esc.clone());
    haus().args(["--color", "always", "fmt", "--check", "syntax/null.haus"]).assert().stderr(esc.clone());
    // JSON never has colors.
    haus().args(["check", "--json", "--color", "always", "syntax/null.haus"]).assert().stdout(esc.not());
}

// ── the conformance suite and the repository ─────────────────────

#[test]
fn the_repository_has_no_errors() {
    let errors = |json: &Json| -> Vec<String> {
        let files = array(json, "files");
        let diagnostics = files.iter().flat_map(|f| array(f, "diagnostics"));
        let errors = diagnostics.filter(|d| str_of(d, "severity") == "error");
        errors.map(|d| format!("{}: {}", str_of(d, "code"), str_of(d, "message"))).collect()
    };
    let (_, json) = check_json(&repo(), &["test-suite/valid", "extensions"]);
    assert!(errors(&json).is_empty(), "{}", pretty(&json));
    let suite = array(&json, "files").len();

    // The examples import the official packages, which are built in.
    let (code, json) = check_json(&repo(), &["examples"]);
    assert_eq!((code, errors(&json)), (0, vec![]), "{}", pretty(&json));
    assert!(suite + array(&json, "files").len() > 40);
}

#[test]
fn invalid_suite_files_are_rejected_with_their_code() {
    let (code, json) = check_json(&repo(), &["test-suite/invalid"]);
    assert_eq!(code, 1);
    let files = array(&json, "files");
    let expected = fs::read_dir(repo().join("test-suite/invalid"))
        .unwrap()
        .filter(|e| e.as_ref().unwrap().path().extension().is_some_and(|x| x == "error"))
        .count();
    assert_eq!(files.len(), expected);
    for file in files {
        let path = str_of(file, "path");
        let error = repo().join(path.strip_suffix(".haus").unwrap().to_owned() + ".error");
        let code = fs::read_to_string(error).unwrap();
        let codes: Vec<&str> = array(file, "diagnostics").iter().map(|d| str_of(d, "code")).collect();
        assert_eq!(codes, [code.trim()], "{path}");
    }
}

#[test]
fn canonical_and_hash_match_the_suite() {
    let valid = repo().join("test-suite/valid");
    let mut n = 0;
    for entry in fs::read_dir(&valid).unwrap() {
        let path = entry.unwrap().path();
        if path.extension().is_none_or(|x| x != "haus") {
            continue;
        }
        n += 1;
        let canonical = fs::read_to_string(path.with_extension("canonical")).unwrap();
        let hash = fs::read_to_string(path.with_extension("hash")).unwrap();
        haus().arg("canonical").arg(&path).assert().success().stdout(canonical.clone());
        haus().arg("hash").arg(&path).assert().success().stdout(hash.clone());
        // Standard input, and the hash of each value.
        haus().arg("hash").write_stdin(fs::read(&path).unwrap()).assert().success().stdout(hash);
        let each = haus().args(["hash", "--each"]).arg(&path).assert().success().get_output().stdout.clone();
        assert_eq!(String::from_utf8(each).unwrap().lines().count(), canonical.lines().count());
    }
    assert!(n >= 20);
}

#[test]
fn canonical_and_hash_of_a_stream() {
    haus()
        .args(["canonical", "-"])
        .write_stdin("1, \"a\", Order { id: 0xFF, \"x-y\": 1e+5 },\n")
        .assert()
        .success()
        .stdout("1\n\"a\"\nOrder{id:255,\"x-y\":1e5}\n");
    // `v` and `v,` are the same file; the empty file hashes the empty text.
    let one = haus().args(["hash", "-"]).write_stdin("Some(1)").assert().success().get_output().stdout.clone();
    haus().args(["hash", "-"]).write_stdin("Some(1),").assert().stdout(String::from_utf8(one.clone()).unwrap());
    haus().args(["hash", "--each", "-"]).write_stdin("Some(1),").assert().stdout(String::from_utf8(one).unwrap());
    haus()
        .arg("hash")
        .write_stdin("")
        .assert()
        .success()
        .stdout("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\n");
}

#[test]
fn canonical_and_hash_errors() {
    haus()
        .args(["canonical", "-"])
        .write_stdin("1,\n2 3,\n")
        .assert()
        .code(1)
        .stderr(predicate::str::contains("error[missing-comma]").and(predicate::str::contains("<stdin>:2:3")));
    haus().args(["hash", "-"]).write_stdin("[1,").assert().code(1).stdout("");
    haus().args(["hash", "nowhere.haus"]).assert().code(2);
}

#[test]
fn an_integer_of_any_size_has_a_canonical_form_and_hash() {
    // 1300 digits: beyond the default number limit, read with a raised one; written in decimal (spec §12).
    let huge = "9".repeat(1300);
    let input = format!("1, {{ a: [{huge}] }},\n");
    haus()
        .args(["canonical", "--max-number-length", "2000", "-"])
        .write_stdin(input.clone())
        .assert()
        .success()
        .stdout(format!("1\n{{a:[{huge}]}}\n"));
    for args in [&["hash", "--each"][..], &["hash"]] {
        haus()
            .args(args)
            .args(["--max-number-length", "2000", "-"])
            .write_stdin(input.clone())
            .assert()
            .success()
            .stdout(predicate::str::is_match("^([0-9a-f]{64}\n)+$").unwrap());
    }
    // With the default limit, it is a syntax error at the literal.
    haus()
        .args(["canonical", "-"])
        .write_stdin(input)
        .assert()
        .code(1)
        .stderr(predicate::str::contains("error[number-too-long]").and(predicate::str::contains("<stdin>:1:10")));
}

// ── live streams (`tail -f x.haus | haus …`) ───────────────────

/// `haus` reading a stream that is still being written: standard input stays
/// open, and each line of output must come before it is closed.
struct Live {
    child: Child,
    stdin: Option<ChildStdin>,
    lines: Receiver<String>,
}

impl Live {
    fn start(dir: &Path, args: &[&str]) -> Live {
        let mut child = std::process::Command::new(env!("CARGO_BIN_EXE_haus"))
            .current_dir(dir)
            .args(args)
            .env_remove("NO_COLOR")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let stdout = child.stdout.take().unwrap();
        let (send, lines) = mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                if send.send(line.unwrap()).is_err() {
                    break;
                }
            }
        });
        Live { stdin: child.stdin.take(), child, lines }
    }

    fn send(&mut self, text: &str) {
        let stdin = self.stdin.as_mut().unwrap();
        stdin.write_all(text.as_bytes()).unwrap();
        stdin.flush().unwrap();
    }

    /// The next line of output, while standard input is still open.
    fn line(&self) -> String {
        self.lines.recv_timeout(Duration::from_secs(5)).expect("a line of output within 5 s")
    }

    /// The lines of output up to the one that starts with `end`, without
    /// the empty lines before them.
    fn lines_to(&self, end: &str) -> Vec<String> {
        let mut out = vec![self.line()];
        while out[0].is_empty() {
            out[0] = self.line();
        }
        while !out.last().unwrap().starts_with(end) {
            out.push(self.line());
        }
        out
    }

    /// Close standard input: the rest of the output, and the exit code.
    fn close(mut self) -> (Vec<String>, i32) {
        drop(self.stdin.take());
        let code = self.child.wait().unwrap().code().unwrap();
        (self.lines.iter().collect(), code)
    }
}

#[test]
fn canonical_and_hash_each_print_each_value_as_it_comes() {
    let mut live = Live::start(&fixtures(), &["canonical"]);
    live.send("A { x: 1 },\n");
    assert_eq!(live.line(), "A{x:1}");
    live.send("B(2.50),\n");
    assert_eq!(live.line(), "B(2.50)");
    assert_eq!(live.close(), (vec![], 0));

    let hash = |text: &str| haus::hash(&haus::parse(text).unwrap()[0]);
    let mut live = Live::start(&fixtures(), &["hash", "--each", "-"]);
    live.send("A { x: 1 },\n");
    assert_eq!(live.line(), hash("A { x: 1 }"));
    live.send("// a comment\nB,\n");
    assert_eq!(live.line(), hash("B"));
    assert_eq!(live.close(), (vec![], 0));
}

#[test]
fn check_stdin_reports_each_value_as_it_comes() {
    let mut live = Live::start(&fixtures(), &["check", "--color", "never", "-"]);
    live.send("{ a: 1 },\n");
    live.send("{ b: [1 2] },\n");
    let error = live.lines_to("  = docs");
    assert_eq!(error[0], "error[missing-comma]: expected ',' or ']', found '2'");
    assert_eq!(error[1], " --> <stdin>:2:9");
    assert_eq!(error[3], "2 | { b: [1 2] },");
    // A syntax error ends the stream: the summary comes without waiting for the rest.
    assert_eq!(live.line(), "");
    assert_eq!(live.line(), "Checked 1 file: 1 error.");
    assert_eq!(live.close(), (vec![], 1));
}

#[test]
fn check_stdin_against_a_stream_schema_reports_each_value_as_it_comes() {
    let dir = tempfile::tempdir().unwrap();
    let schema = "type Shape = closed < Circle { r: Float64 } | Square { side: Float64 } >\ntype Root = Stream Shape\n";
    fs::write(dir.path().join("shapes.schema.haus"), schema).unwrap();
    let mut live = Live::start(dir.path(), &["check", "--color", "never", "--schema", "shapes.schema.haus", "-"]);
    live.send("Square { side: 2.0 },\n");
    live.send("Square { side: \"2\" },\n");
    let error = live.lines_to("  = docs");
    assert_eq!(error[0], "error[type-mismatch]: expected Float64, found the string \"2\"");
    assert_eq!(error[1], " --> <stdin>:2:16");
    assert!(error.contains(&"  = at: $[1].side".to_owned()), "{error:?}");
    // The check goes on: two values on one line, the second one wrong.
    live.send("Circle { r: 1.0 }, Circle { r: Some(1) },\n");
    let error = live.lines_to("  = docs");
    assert_eq!(error[0], "error[type-mismatch]: expected Float64, found the tag Some");
    assert_eq!(error[1], " --> <stdin>:3:32");
    assert!(error.contains(&"  = at: $[3].r".to_owned()), "{error:?}");
    let (rest, code) = live.close();
    assert_eq!((rest, code), (vec!["".to_owned(), "Checked 1 file: 2 errors.".to_owned()], 1));
}

#[test]
fn check_stdin_against_a_document_schema_rejects_a_second_value() {
    let mut live = Live::start(&fixtures(), &["check", "--color", "never", "--schema", SHAPE, "-"]);
    live.send("Square { side: 2.0 },\n");
    live.send("Square { side: 3.0 },\n");
    let error = live.lines_to("  = docs");
    assert_eq!(error[0], "error[not-one-value]: expected one value (Shape is not a Stream), found more than one");
    assert_eq!(error[1], " --> <stdin>:2:1");
    live.send("Square { side: \"not checked\" },\n");
    let (rest, code) = live.close();
    assert_eq!((rest, code), (vec!["".to_owned(), "Checked 1 file: 1 error.".to_owned()], 1));
}

#[test]
fn fmt_compact_stdin_writes_each_value_as_it_comes() {
    for (layout, first) in [("compact", "{ a: 1, b: [2] },"), ("minimised", "{a:1,b:[2]},")] {
        let mut live = Live::start(&fixtures(), &["fmt", "--layout", layout, "-"]);
        live.send("{a:1,\n// c\nb:[2]},\n");
        assert_eq!(live.line(), first);
        live.send("  Tag,\n");
        assert_eq!(live.line(), "Tag,");
        live.send("Last");
        // The last value has no comma: it is complete only at the end of the input.
        assert_eq!(live.close(), (vec!["Last,".to_owned()], 0));
    }
    // A lone value keeps the comma it came with: when it was written, more could have come.
    haus().args(["fmt", "--layout", "compact", "-"]).write_stdin("{ a: 1 },\n").assert().stdout("{ a: 1 },\n");
    haus().args(["fmt", "--layout", "compact", "-"]).write_stdin("{ a: 1 }\n").assert().stdout("{ a: 1 }\n");
}

/// `text` without its ANSI codes.
fn strip_ansi(text: &str) -> String {
    let mut out = String::new();
    let mut rest = text;
    while let Some(i) = rest.find("\x1b[") {
        out.push_str(&rest[..i]);
        rest = &rest[i + rest[i..].find('m').unwrap() + 1..];
    }
    out.push_str(rest);
    out
}

#[test]
fn haus_text_is_colored_only_when_asked_for() {
    let input = "// c\nOrder { id: 1, \"x-y\": \"a\\tb\", raw: x\"00ff\", ok: True, n: -1.5e3 },\nB,\n";
    let commands: [&[&str]; 4] =
        [&["canonical"], &["fmt", "-"], &["fmt", "--layout", "compact", "-"], &["fmt", "--layout", "minimised", "-"]];
    for args in commands {
        let run = |color: &[&str]| {
            let out = haus().args(color).args(args).write_stdin(input).output().unwrap();
            assert!(out.status.success(), "{args:?}");
            String::from_utf8(out.stdout).unwrap()
        };
        // Not a terminal: exactly the plain text.
        let plain = run(&[]);
        assert!(!plain.contains('\x1b'), "{args:?}");
        assert_eq!(run(&["--color", "never"]), plain);
        let colored = run(&["--color", "always"]);
        assert_ne!(colored, plain, "{args:?}");
        assert_eq!(strip_ansi(&colored), plain, "{args:?}");
        assert!(colored.contains("\x1b[36mOrder\x1b[0m"), "{args:?}: {colored:?}");
        assert!(colored.contains("\x1b[33m1\x1b[0m"), "{args:?}: {colored:?}");
    }
    let colored = haus().args(["--color", "always", "fmt", "-"]).write_stdin(input).output().unwrap().stdout;
    let colored = String::from_utf8(colored).unwrap();
    for part in ["\x1b[2m// c\x1b[0m", "\x1b[34m\"x-y\"\x1b[0m", "\x1b[1;32m\\t\x1b[0m", "\x1b[35mx\"00ff\"\x1b[0m"] {
        assert!(colored.contains(part), "{part:?}: {colored:?}");
    }
    // Hashes and check's JSON are never colored.
    let hashes = haus().args(["hash", "--each", "--color", "always", "-"]).write_stdin(input).output().unwrap().stdout;
    assert!(!hashes.contains(&0x1b));
}

// ── fmt ──────────────────────────────────────────────────────────

#[test]
fn fmt_check_lists_files_that_would_change() {
    let before = fs::read_to_string(fixtures().join("fmt/messy.haus")).unwrap();
    haus().args(["fmt", "--check", "fmt"]).assert().code(1).stdout("fmt/messy.haus\n");
    assert_eq!(fs::read_to_string(fixtures().join("fmt/messy.haus")).unwrap(), before, "--check writes nothing");
    haus().args(["fmt", "--check", "fmt/clean.haus"]).assert().success().stdout("");
}

#[test]
fn fmt_rewrites_in_place_and_is_idempotent() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("messy.haus");
    fs::copy(fixtures().join("fmt/messy.haus"), &file).unwrap();
    fs::write(dir.path().join("s.schema.haus"), "type   Root = {a:Int}\n").unwrap();
    haus().current_dir(dir.path()).args(["fmt", "."]).assert().success().stdout("./messy.haus\n");
    insta::assert_snapshot!(fs::read_to_string(&file).unwrap());
    haus().current_dir(dir.path()).args(["fmt", "--check", "."]).assert().success().stdout("");
    haus().current_dir(dir.path()).args(["fmt", "."]).assert().success().stdout("");
    assert_eq!(fs::read_to_string(dir.path().join("s.schema.haus")).unwrap(), "type   Root = {a:Int}\n");
}

#[test]
fn fmt_never_writes_a_file_with_a_syntax_error() {
    let dir = tempfile::tempdir().unwrap();
    let broken = dir.path().join("broken.haus");
    let messy = dir.path().join("messy.haus");
    fs::write(&broken, "{ a:   1, b: null }\n").unwrap();
    fs::copy(fixtures().join("fmt/messy.haus"), &messy).unwrap();
    haus()
        .current_dir(dir.path())
        .args(["fmt", "broken.haus", "messy.haus"])
        .assert()
        .code(1)
        .stdout("messy.haus\n")
        .stderr(predicate::str::contains("error[null-literal]").and(predicate::str::contains("broken.haus:1:14")));
    assert_eq!(fs::read_to_string(&broken).unwrap(), "{ a:   1, b: null }\n");
}

#[test]
fn fmt_stdin_to_stdout() {
    haus()
        .args(["fmt", "-"])
        .write_stdin("{a:1,b:[Some(2)]}")
        .assert()
        .success()
        .stdout("{\n  a: 1,\n  b: [Some(2)],\n}\n");
    // Standard output needs no --drop-comments. `--style` is the layout's older name.
    for layout in ["--layout", "--style"] {
        haus()
            .args(["fmt", layout, "compact", "-"])
            .write_stdin("{a:1,\n// c\nb:[2]}")
            .assert()
            .success()
            .stdout("{ a: 1, b: [2] }\n");
    }
    for name in ["minimised", "minimized"] {
        haus()
            .args(["fmt", "--layout", name, "-"])
            .write_stdin("{ a: 1_000, // c\n b: [x\"9f86 d081\", Tag { c: 0xFF }] }, 2,")
            .assert()
            .success()
            .stdout("{a:1_000,b:[x\"9f86 d081\",Tag{c:0xFF}]},\n2,\n");
    }
    haus().args(["fmt", "--indent", "4", "-"]).write_stdin("{ a: 1 }").assert().stdout("{\n    a: 1,\n}\n");
    haus()
        .args(["fmt", "--width", "10", "-"])
        .write_stdin("Money(7.90, EUR)")
        .assert()
        .stdout("Money(\n  7.90,\n  EUR,\n)\n");
    // Spec §11: 0 means what it says, never "the default".
    haus()
        .args(["fmt", "--indent", "0", "-"])
        .write_stdin("{ a: [1], b: \"one\\ntwo\" }")
        .assert()
        .success()
        .stdout("{\na: [1],\nb: \"\"\"\none\ntwo\n\"\"\",\n}\n");
    haus()
        .args(["fmt", "--width", "0", "-"])
        .write_stdin("[Some(1), None]")
        .assert()
        .success()
        .stdout("[\n  Some(\n    1,\n  ),\n  None,\n]\n");
    haus().args(["fmt", "--check", "-"]).write_stdin("[1]").assert().code(1).stdout("<stdin>\n");
    haus().args(["fmt", "--check", "-"]).write_stdin("[1]\n").assert().success().stdout("");
    haus().args(["fmt", "-"]).write_stdin("[1 2]").assert().code(1).stdout("");
}

#[test]
fn fmt_stream_puts_a_comma_after_a_single_value() {
    // Spec §11: a stream with one item so far is written as a stream, in every layout.
    let one = "// log\nPaged { n: 1 } // first";
    haus()
        .args(["fmt", "--stream", "-"])
        .write_stdin(one)
        .assert()
        .success()
        .stdout("// log\nPaged {\n  n: 1,\n}, // first\n");
    haus().args(["fmt", "-"]).write_stdin(one).assert().success().stdout("// log\nPaged {\n  n: 1,\n} // first\n");
    for (layout, out) in [("compact", "Paged { n: 1 },\n"), ("minimised", "Paged{n:1},\n")] {
        haus().args(["fmt", "--stream", "--layout", layout, "-"]).write_stdin(one).assert().success().stdout(out);
        // Value by value from a pipe too: the lone value gets its comma.
        haus().args(["fmt", "--stream", "--layout", layout, "-"]).write_stdin("Paged { n: 1 }\n").assert().stdout(out);
    }
    // More than one value, or none: as without the option.
    haus().args(["fmt", "--stream", "-"]).write_stdin("1, 2").assert().success().stdout("1,\n2,\n");
    haus().args(["fmt", "--stream", "-"]).write_stdin("// only\n").assert().success().stdout("// only\n");
    haus().args(["fmt", "--stream", "--check", "-"]).write_stdin("1\n").assert().code(1).stdout("<stdin>\n");
    haus().args(["fmt", "--stream", "--check", "-"]).write_stdin("1,\n").assert().success().stdout("");
    // In place.
    let dir = tempfile::tempdir().unwrap();
    let log = dir.path().join("log.haus");
    fs::write(&log, "Paged { n: 1 }\n").unwrap();
    haus().current_dir(dir.path()).args(["fmt", "--stream", "log.haus"]).assert().success().stdout("log.haus\n");
    assert_eq!(fs::read_to_string(&log).unwrap(), "Paged {\n  n: 1,\n},\n");
}

#[test]
fn fmt_layouts() {
    let file = fs::read_to_string(fixtures().join("fmt/messy.haus")).unwrap();
    let layout = |name: &str| {
        let out = haus().args(["fmt", "--layout", name, "-"]).write_stdin(file.clone()).output().unwrap();
        assert!(out.status.success(), "{name}");
        format!("── {name}\n{}", String::from_utf8(out.stdout).unwrap())
    };
    insta::assert_snapshot!(["pretty", "compact", "minimised"].map(layout).join(""));
}

#[test]
fn fmt_in_place_drops_comments_only_when_asked() {
    let dir = tempfile::tempdir().unwrap();
    let commented = dir.path().join("commented.haus");
    let plain = dir.path().join("plain.haus");
    fs::write(&commented, "{ a: 1, // why\n b: 2 }\n").unwrap();
    fs::write(&plain, "{ a: 1,\n b: 2 }\n").unwrap();
    for layout in ["compact", "minimised"] {
        // Refused for the file with comments, which stays as it was; the other one is rewritten.
        haus()
            .current_dir(dir.path())
            .args(["fmt", "--layout", layout, "commented.haus", "plain.haus"])
            .assert()
            .code(2)
            .stdout("plain.haus\n")
            .stderr(format!(
                "error: commented.haus: not rewritten: it has comments, which the {layout} layout drops \
                 (pass --drop-comments to drop them, or format to standard output)\n"
            ));
        assert_eq!(fs::read_to_string(&commented).unwrap(), "{ a: 1, // why\n b: 2 }\n");
        // --check writes nothing, so it only lists the file.
        haus()
            .current_dir(dir.path())
            .args(["fmt", "--check", "--layout", layout, "commented.haus"])
            .assert()
            .code(1)
            .stdout("commented.haus\n");
    }
    assert_eq!(fs::read_to_string(&plain).unwrap(), "{a:1,b:2}\n");
    haus()
        .current_dir(dir.path())
        .args(["fmt", "--layout", "minimised", "--drop-comments", "commented.haus"])
        .assert()
        .success()
        .stdout("commented.haus\n");
    assert_eq!(fs::read_to_string(&commented).unwrap(), "{a:1,b:2}\n");
    // Pretty keeps comments, so it needs no option.
    fs::write(&commented, "{ a: 1, // why\n b: 2 }\n").unwrap();
    haus().current_dir(dir.path()).args(["fmt", "commented.haus"]).assert().success().stdout("commented.haus\n");
    assert_eq!(fs::read_to_string(&commented).unwrap(), "{\n  a: 1, // why\n  b: 2,\n}\n");
}

#[test]
fn every_form_of_the_same_data_has_the_same_hash() {
    let file = fs::read(fixtures().join("fmt/messy.haus")).unwrap();
    let run = |args: &[&str], input: &[u8]| haus().args(args).write_stdin(input).output().unwrap().stdout;
    let hash = run(&["hash", "-"], &file);
    assert_eq!(hash.len(), 65);
    for layout in ["pretty", "compact", "minimised"] {
        let formatted = run(&["fmt", "--layout", layout, "-"], &file);
        assert_ne!(formatted, file);
        assert_eq!(run(&["hash", "-"], &formatted), hash, "{layout}");
    }
    assert_eq!(run(&["hash", "-"], &run(&["canonical", "-"], &file)), hash, "canonical");
    haus()
        .args(["hash", "--help"])
        .assert()
        .success()
        .stdout(predicate::str::contains("minimised layouts and the canonical form of the same data all have"));
}

#[test]
fn fmt_refuses_schema_files() {
    haus()
        .args(["fmt", "schemas/old.schema.haus"])
        .assert()
        .code(2)
        .stderr(predicate::str::contains("schema files are not formatted"));
}

// ── hostile files and names ─────────────────────────────────────

/// A FIFO in `dir`; `writer`, if given, is what a process that starts late writes to it.
#[cfg(unix)]
fn fifo(path: &Path, writer: Option<&'static str>) {
    assert!(std::process::Command::new("mkfifo").arg(path).status().unwrap().success());
    if let Some(text) = writer {
        let path = path.to_owned();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(100));
            fs::write(path, text)
        });
    }
}

/// `haus` in `dir`, which must end by itself: the exit code and all it wrote.
#[cfg(unix)]
fn ends(dir: &Path, args: &[&str]) -> (Option<i32>, String) {
    let out = haus().current_dir(dir).args(args).timeout(Duration::from_secs(20)).output().unwrap();
    (out.status.code(), String::from_utf8([out.stdout, out.stderr].concat()).unwrap())
}

/// A data file the user names is read whatever it is, as standard input is:
/// a FIFO, once its writer writes, and what a shell makes of `<(cmd)`.
#[cfg(unix)]
#[test]
fn a_fifo_named_as_a_data_file_is_read() {
    for (args, text, code, shown) in [
        (&["check", "pipe.haus"][..], "1, 2,", 0, "Checked 1 file: no problems."),
        (&["check", "pipe.haus"], "[1 2]", 1, "pipe.haus:1:4"),
        (&["check", "--json", "pipe.haus"], "[1 2]", 1, "missing-comma"),
        (&["fmt", "--check", "pipe.haus"], "[1, 2]\n", 0, ""),
        (&["fmt", "--check", "pipe.haus"], "[1,2]", 1, "pipe.haus\n"),
        (&["canonical", "pipe.haus"], "[1, 2]", 0, "[1,2]\n"),
    ] {
        let dir = tempfile::tempdir().unwrap();
        fifo(&dir.path().join("pipe.haus"), Some(text));
        let (got, out) = ends(dir.path(), args);
        assert_eq!(got, Some(code), "{args:?}: {out}");
        assert!(out.contains(shown), "{args:?}: {out}");
    }
    let shell = |line: &str| {
        let bin = assert_cmd::cargo::cargo_bin!("haus");
        let mut bash = assert_cmd::Command::new("bash");
        bash.args(["-c", line]).env("HAUS", bin).timeout(Duration::from_secs(20)).output().unwrap()
    };
    assert_eq!(shell(r#""$HAUS" check <(echo "[1, 2]")"#).status.code(), Some(0));
    assert_eq!(shell(r#""$HAUS" check <(echo "[1 2]")"#).status.code(), Some(1));
}

/// Any other file is read only if it is a regular one, and is never waited
/// for: a schema, one that `fmt` rewrites, and what is found in a directory.
#[cfg(unix)]
#[test]
fn other_files_are_regular_ones() {
    let dir = tempfile::tempdir().unwrap();
    for name in ["pipe.haus", "pipe.schema.haus", "x.schema.haus"] {
        fifo(&dir.path().join(name), None);
    }
    fs::write(dir.path().join("x.haus"), "1\n").unwrap();
    for args in [&["check", "pipe.schema.haus"][..], &["fmt", "pipe.haus"]] {
        let (code, text) = ends(dir.path(), args);
        assert_eq!(code, Some(2), "{args:?}: {text}");
        assert!(text.contains("not a regular file"), "{args:?}: {text}");
    }
    for args in [&["check", "x.haus"][..], &["check", "."], &["fmt", "."], &["fmt", "--check", "."]] {
        assert_eq!(ends(dir.path(), args).0, Some(0), "{args:?}");
    }
    // A link the user names is followed.
    std::os::unix::fs::symlink("x.haus", dir.path().join("link.haus")).unwrap();
    assert_eq!(ends(dir.path(), &["check", "link.haus"]).0, Some(0));
    assert_eq!(ends(dir.path(), &["fmt", "link.haus"]).0, Some(0));
}

/// A schema file larger than a build reads is refused as one, not read for an excerpt.
#[test]
fn a_schema_file_that_is_too_large() {
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("big.schema.haus"), format!("type Root = Int\n//{}", "x".repeat(1024 * 1024))).unwrap();
    let (code, json) = check_json(dir.path(), &["big.schema.haus"]);
    let file = &array(&json, "files")[0];
    assert_eq!((code, str_of(&array(file, "diagnostics")[0], "code")), (1, "file-too-large"));
}

/// `invalid-secret` shows nothing of the value, in any output, however many
/// lines it has (spec §15, §17).
#[test]
fn an_invalid_secret_is_not_shown() {
    let dir = tempfile::tempdir().unwrap();
    let schema = "type Key = { key: Secret String, n: Int }\ntype Root = Key\ntype All = Stream Key\n";
    fs::write(dir.path().join("x.schema.haus"), schema).unwrap();
    for value in [
        "4711",
        "{ a: \"hunter2\" }",
        "{\n  a: \"hunter2\",\n  b: 4711 }",
        "[\"\"\"\n    hunter2\n    4711\n    \"\"\"]",
        "/* hunter2 */ 4711",
        "Hunter2",
    ] {
        fs::write(dir.path().join("x.haus"), format!("{{ key: {value}, n: 1 }},\n")).unwrap();
        let text = fs::read_to_string(dir.path().join("x.haus")).unwrap();
        for (args, stdin) in [
            (&["check", "x.haus"][..], false),
            (&["check", "--color", "always", "x.haus"], false),
            (&["check", "--json", "x.haus"], false),
            (&["check", "--schema", "x.schema.haus#All", "x.haus"], false),
            (&["check", "--schema", "x.schema.haus", "-"], true),
            (&["check", "--schema", "x.schema.haus#All", "-"], true),
            (&["check", "--json", "--schema", "x.schema.haus", "-"], true),
        ] {
            let input = if stdin { text.as_str() } else { "" };
            let out = haus().current_dir(dir.path()).args(args).write_stdin(input).output().unwrap();
            let shown = String::from_utf8([out.stdout, out.stderr].concat()).unwrap();
            assert_eq!(out.status.code(), Some(1), "{shown}");
            assert!(shown.contains("invalid-secret") && shown.contains(".key"), "{shown}");
            let leaked = ["unter2", "4711", "a:", "\"\"\""].iter().find(|s| shown.contains(**s));
            assert_eq!(leaked, None, "{args:?} {value:?}: {shown}");
        }
    }
}

/// The schema of the tests of what is shown beside a secret.
const SECRETS: &str = "type Root = closed {
  key?: Secret String, maybe?: Maybe (Secret String), n?: Int, at?: Date, open?: Any, auth?: Auth, plain?: Plain,
  mail?: Mail,
}
type Auth = closed < Token (Secret String) | Basic | Login { pass: Secret String } | Move Plain >
type Plain = closed { x: Int }
type Mail = closed < Mail Int >
  by \"test\"
  where Mail(n):
    n in 1..5 otherwise \"not a mail\"
  ok  Mail(1)
  bad Mail(6)
type All = Stream Root
import std/time (Date)
";

/// The text output and the JSON of `text` checked as a file and on standard
/// input, as `Root` and as a stream of them.
fn checked_with_secrets(text: &str) -> Vec<String> {
    let dir = tempfile::tempdir().unwrap();
    let (types, import) = SECRETS.split_once("import").unwrap();
    fs::write(dir.path().join("s.schema.haus"), format!("import{import}{types}")).unwrap();
    fs::write(dir.path().join("x.haus"), text).unwrap();
    ["s.schema.haus", "s.schema.haus#All"]
        .into_iter()
        .flat_map(|schema| [vec!["--schema", schema, "x.haus"], vec!["--schema", schema, "-"]])
        .flat_map(|args| [args.clone(), [vec!["--json"], args].concat()])
        .map(|args| {
            let out = haus().current_dir(dir.path()).arg("check").args(args).write_stdin(text).output().unwrap();
            let shown = String::from_utf8([out.stdout, out.stderr].concat()).unwrap();
            assert_eq!(out.status.code(), Some(1), "{text}: {shown}");
            shown
        })
        .collect()
}

/// When the type a file is checked with has a `Secret` in it, an error shows
/// only its own text of the line, and nothing if a secret may be in that, in
/// its message neither (spec §15): each with its code.
#[test]
fn nothing_beside_an_error_or_in_it_shows_a_secret() {
    for (text, code) in [
        // Beside the error, before and after it, and on other lines.
        (r#"{ key: "hunter2", n: "x" }"#, "type-mismatch"),
        (r#"{ n: "x", key: "hunter2" }"#, "type-mismatch"),
        ("{ key: \"hunter2\", n: \"\"\"\n  x\n  \"\"\", maybe: Some(\"hunter2\") }", "type-mismatch"),
        (r#"{ key: "hunter2", at: Date("2026-13-01") }"#, "invalid-time"),
        (r#"{ key: "hunter2", mail: Mail(9) }"#, "rule-rejected"),
        (r#"{ key: "hunter2", plain: { x: 1, y: 2 } }"#, "unknown-field"),
        (r#"{ key: "hunter2", plain: {} }"#, "missing-field"),
        // The error is at the secret, not yet known as one.
        (r#"{ maybe: "hunter2" }"#, "type-mismatch"),
        ("{ maybe: 4711 }", "type-mismatch"),
        ("{ maybe: Hunter2 }", "unknown-tag"),
        (r#"{ maybe: Some("hunter2", 1) }"#, "wrong-payload"),
        (r#"{ auth: "hunter2" }"#, "type-mismatch"),
        (r#"{ auth: Token("hunter2", 1) }"#, "wrong-payload"),
        (r#"{ auth: Basic("hunter2") }"#, "wrong-payload"),
        (r#"{ auth: Login("hunter2") }"#, "wrong-payload"),
        (r#"{ auth: Move("hunter2") }"#, "wrong-payload"),
        (r#"{ auth: Tokn("hunter2") }"#, "unknown-tag"),
        (r#"{ auth: Login { pas: "hunter2" } }"#, "missing-field"),
        // Where no secret goes: its type isn't known.
        (r#"{ n: { key: "hunter2" } }"#, "type-mismatch"),
        (r#"{ n: ["hunter2"] }"#, "type-mismatch"),
        (r#"{ kye: "hunter2" }"#, "unknown-field"),
        (r#""hunter2""#, "type-mismatch"),
        // The text itself is wrong.
        ("{ key: hunter2 }", "bare-identifier"),
        (r#"{ key: "hunter2" n: 1 }"#, "missing-comma"),
        (r#"{ key: "hunter2 }"#, "unterminated-string"),
        (r#"{ key: "\hunter2" }"#, "invalid-escape"),
        (r#"{ "hunter2": 1, "hunter2": 2 }"#, "duplicate-key"),
        ("{ key: Hunter2 { a: 1 } { b: 2 } }", "missing-comma"),
    ] {
        for shown in checked_with_secrets(text) {
            assert!(shown.contains(code), "{text}: {shown}");
            // A key is a name, which a path gives; nothing else of these texts is.
            let leaked = ["hunter2", "Hunter2", "4711"].iter().find(|s| shown.contains(**s));
            assert_eq!(leaked, None, "{text}: {shown}");
        }
    }
    // More than one value, where one goes: the second has no type.
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("s.schema.haus"), "type Root = { key: Secret String }").unwrap();
    fs::write(dir.path().join("x.haus"), "{ key: \"a\" }, { key: \"hunter2\" }").unwrap();
    for args in [&["x.haus"][..], &["-"], &["--json", "x.haus"]] {
        let mut check = haus();
        check.current_dir(dir.path()).args(["check", "--schema", "s.schema.haus"]).args(args);
        check.write_stdin(fs::read(dir.path().join("x.haus")).unwrap());
        let hidden = predicate::str::contains("not-one-value").and(predicate::str::contains("hunter2").not());
        check.assert().code(1).stdout(hidden);
    }
}

/// What is shown then: the error's own text between `…`, at its place.
#[test]
fn an_error_beside_a_secret_shows_its_own_text() {
    let [text, json, ..] = &checked_with_secrets(r#"{ key: "hunter2", n: "x", at: Date("2026-01-01") }"#)[..] else {
        panic!("no output")
    };
    assert!(text.contains("x.haus:1:22\n") && text.contains("1 | …\"x\"…\n"), "{text}");
    assert!(text.contains("expected Int, found the string \"x\""), "{text}");
    assert!(json.contains("\"line\":1,\"column\":22"), "{json}");
    // On a line of its own there is no `…`.
    let text = &checked_with_secrets("{ key: \"hunter2\", n:\n\"x\"\n}")[0];
    assert!(text.contains("2 | \"x\"\n"), "{text}");
    // Without a Secret in the type checked, the line is shown, whatever else the schema has.
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("x.schema.haus"), "type Root = { a: String, n: Int }\ntype Other = Secret Root").unwrap();
    fs::write(dir.path().join("x.haus"), r#"{ a: "b", n: "x" }"#).unwrap();
    let line = predicate::str::contains(r#"1 | { a: "b", n: "x" }"#);
    haus().current_dir(dir.path()).args(["check", "x.haus"]).assert().code(1).stdout(line);
}

/// A schema that can't be loaded may have secrets: a syntax error in its data shows nothing.
#[test]
fn a_syntax_error_beside_a_broken_schema_shows_no_text() {
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("x.schema.haus"), "type Root = { key: Secret Strin }").unwrap();
    fs::write(dir.path().join("x.haus"), "{ key: hunter2 }").unwrap();
    let hidden = || predicate::str::contains("bare-identifier").and(predicate::str::contains("hunter2").not());
    haus().current_dir(dir.path()).args(["check", "x.haus"]).assert().code(1).stdout(hidden());
    let mut check = haus();
    check.current_dir(dir.path()).args(["check", "--schema", "x.schema.haus", "-"]).write_stdin("{ key: hunter2 }");
    check.assert().code(1).stdout(hidden());
}

/// A file's name is shown with its control and bidirectional characters
/// escaped, so that it can't write to the terminal or forge a line; JSON has
/// it whole.
#[cfg(unix)]
#[test]
fn file_names_are_escaped() {
    let dir = tempfile::tempdir().unwrap();
    let name = "a\u{1b}[31m\u{202e}b\nerror.haus";
    let shown = r"a\u{1B}[31m\u{202E}b\u{A}error.haus";
    fs::write(dir.path().join(name), "[1 2]").unwrap();
    for args in
        [&["check", name][..], &["check", "."], &["fmt", name], &["check", "no\u{1b}[31m.haus"], &["canonical", name]]
    {
        let out = haus().current_dir(dir.path()).args(args).output().unwrap();
        let text = String::from_utf8([out.stdout, out.stderr].concat()).unwrap();
        assert!(!text.contains(['\u{1b}', '\u{202e}']), "{args:?}: {text:?}");
        assert!(text.contains(shown) || args[1].starts_with("no"), "{args:?}: {text:?}");
    }
    fs::write(dir.path().join(name), "[1,2]").unwrap();
    haus().current_dir(dir.path()).args(["fmt", "--check", name]).assert().code(1).stdout(format!("{shown}\n"));
    let (_, json) = check_json(dir.path(), &[name]);
    assert_eq!(str_of(&array(&json, "files")[0], "path"), name);
}

/// The values before an error are handled, also when they are read with it.
#[test]
fn values_before_an_error_are_handled_first() {
    haus().args(["canonical"]).write_stdin("1, 2, [1 2],").assert().code(1).stdout("1\n2\n");
    haus().args(["hash"]).write_stdin("1, 2, [1 2],").assert().code(1).stdout("");
    let dir = tempfile::tempdir().unwrap();
    fs::write(dir.path().join("s.schema.haus"), "type Root = Stream String").unwrap();
    let mut check = haus();
    check.current_dir(dir.path()).args(["check", "--schema", "s.schema.haus", "-"]).write_stdin("1, \"ok\", [1 2],");
    let out = predicate::str::contains("type-mismatch").and(predicate::str::contains("missing-comma"));
    check.assert().code(1).stdout(out);
}
