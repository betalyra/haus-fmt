//! `haus package check`, run as a process: the package in
//! tests/fixtures/packages/good passes; each check fails on a copy of it
//! with one thing broken; the official extensions pass.

use assert_cmd::cargo::cargo_bin_cmd;
use haus::json::Json;
use std::fs;
use std::path::{Path, PathBuf};
use tempfile::TempDir;

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/packages")
}

fn repo() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

/// `haus package check …` in `dir`: the exit code and the standard output.
fn run(dir: &Path, args: &[&str]) -> (i32, String) {
    let out = cargo_bin_cmd!("haus").current_dir(dir).args(["package", "check"]).args(args).output().unwrap();
    (out.status.code().unwrap(), String::from_utf8(out.stdout).unwrap())
}

/// `haus package check --json …` in `dir`: the exit code and the document.
fn run_json(dir: &Path, args: &[&str]) -> (i32, Json) {
    let (code, text) = run(dir, &[&["--json"], args].concat());
    assert_eq!(text.matches('\n').count(), 1, "one line of JSON: {text}");
    (code, haus::json::parse(&text).unwrap())
}

fn str_of<'a>(json: &'a Json, name: &str) -> Option<&'a str> {
    match json.get(name) {
        Some(Json::String(s)) => Some(s),
        _ => None,
    }
}

fn array<'a>(json: &'a Json, name: &str) -> &'a [Json] {
    match json.get(name) {
        Some(Json::Array(items)) => items,
        other => panic!("{name}: {other:?}"),
    }
}

/// One diagnostic: severity, code (if any), message and file.
#[derive(Debug)]
struct Found {
    severity: String,
    code: Option<String>,
    message: String,
    file: String,
}

/// The diagnostics of the one package checked.
fn found(json: &Json) -> Vec<Found> {
    let [package] = array(json, "packages") else { panic!("one package: {json:?}") };
    array(package, "diagnostics")
        .iter()
        .map(|d| Found {
            severity: str_of(d, "severity").unwrap().to_owned(),
            code: str_of(d, "code").map(str::to_owned),
            message: str_of(d, "message").unwrap().to_owned(),
            file: str_of(d, "file").unwrap_or_default().to_owned(),
        })
        .collect()
}

fn copy_dir(from: &Path, to: &Path) {
    fs::create_dir_all(to).unwrap();
    for entry in fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let target = to.join(entry.file_name());
        match entry.file_type().unwrap().is_dir() {
            true => copy_dir(&entry.path(), &target),
            false => drop(fs::copy(entry.path(), target).unwrap()),
        }
    }
}

/// The fixtures `good` and `base`, copied into a temporary directory.
fn copy() -> TempDir {
    let dir = tempfile::tempdir().unwrap();
    for name in ["good", "base"] {
        copy_dir(&fixtures().join(name), &dir.path().join(name));
    }
    dir
}

/// Replaces `from` with `to` in the file `file` of the package `good`.
fn edit(dir: &Path, file: &str, from: &str, to: &str) {
    let path = dir.join("good").join(file);
    let text = fs::read_to_string(&path).unwrap();
    assert!(text.contains(from), "{file} has no {from:?}");
    fs::write(&path, text.replacen(from, to, 1)).unwrap();
}

/// Checks `good` after `change`: exactly one diagnostic of `severity`, with
/// `code`, in `file`, its message containing `message`.
fn fails(change: impl FnOnce(&Path), severity: &str, code: &str, file: &str, message: &str) {
    let dir = copy();
    change(dir.path());
    let (exit, json) = run_json(dir.path(), &["good"]);
    let found = found(&json);
    let relevant: Vec<&Found> = found.iter().filter(|f| f.severity == severity).collect();
    assert_eq!(relevant.len(), 1, "one {severity} ({message}): {found:#?}");
    let f = relevant[0];
    assert_eq!(f.code.as_deref(), Some(code), "{f:#?}");
    assert!(f.message.contains(message), "{message:?} in {f:#?}");
    assert_eq!(f.file, format!("good/{file}"), "{f:#?}");
    assert_eq!(exit, if severity == "error" { 1 } else { 0 }, "{found:#?}");
}

fn error(change: impl FnOnce(&Path), code: &str, file: &str, message: &str) {
    fails(change, "error", code, file, message);
}

#[test]
fn a_good_package_passes() {
    let (code, json) = run_json(&fixtures(), &["good", "base"]);
    assert_eq!(code, 0, "{json:?}");
    assert_eq!(json.get("ok"), Some(&Json::Bool(true)));
    let packages = array(&json, "packages");
    assert_eq!(str_of(&packages[0], "name"), Some("@fixture/good"));
    assert_eq!(str_of(&packages[0], "version"), Some("1.0.0"));
    assert!(packages.iter().all(|p| array(p, "diagnostics").is_empty()), "{json:?}");
    let (code, text) = run(&fixtures(), &["good"]);
    assert_eq!((code, text.as_str()), (0, "Checked 1 package: no problems.\n"));
}

#[test]
fn the_extensions_pass() {
    let mut dirs: Vec<String> = fs::read_dir(repo().join("extensions"))
        .unwrap()
        .map(|e| e.unwrap().path())
        .filter(|p| p.join("package.haus").exists())
        .map(|p| p.display().to_string())
        .collect();
    dirs.sort();
    assert!(dirs.len() >= 2, "{dirs:?}");
    let args: Vec<&str> = dirs.iter().map(String::as_str).collect();
    let (_, json) = run_json(&repo(), &args);
    let problems: Vec<String> = array(&json, "packages")
        .iter()
        .flat_map(|p| array(p, "diagnostics"))
        .map(|d| format!("{}: {}", str_of(d, "code").unwrap_or(""), str_of(d, "message").unwrap_or("")))
        .collect();
    assert!(problems.is_empty(), "{problems:#?}");
}

// ── the manifest and the schema ─────────────────────────────

#[test]
fn the_manifest_is_checked() {
    let manifest = |text: &'static str| move |dir: &Path| fs::write(dir.join("good/package.haus"), text).unwrap();
    error(manifest(r#"{ name: "@Fixture/Good", version: "1.0.0" }"#), "package-manifest", "package.haus", "");
    error(manifest(r#"{ name: "@fixture/good", version: "1.0" }"#), "package-manifest", "package.haus", "1.0");
    // A former schema field is ignored.
    fails(
        manifest(r#"{ name: "@fixture/good", version: "1.0.0", schema: "../../secret" }"#),
        "warning",
        "package-manifest",
        "package.haus",
        "ignored",
    );
    error(
        |dir| fs::remove_file(dir.join("good/package.haus")).unwrap(),
        "import-not-found",
        "package.haus",
        "is not a schema package",
    );
}

#[test]
fn the_schema_is_checked_with_its_imports() {
    error(|dir| edit(dir, "schema.haus", "total: Total", "total: Totl"), "unknown-type", "schema.haus", "Totl");
    // A package's schema imports packages, never files.
    error(
        |dir| {
            fs::write(dir.join("good/near.schema.haus"), "type Near = Int\n").unwrap();
            edit(dir, "schema.haus", "type Order", "import ./near (Near)\ntype Order");
        },
        "package-path",
        "schema.haus",
        "can't import files",
    );
    // An import that no wrapper declares, found nowhere.
    let dir = copy();
    edit(dir.path(), "schema.haus", "type Order", "import @fixture/gone (Gone)\ntype Order");
    let (code, json) = run_json(dir.path(), &["good"]);
    let found = found(&json);
    assert_eq!(code, 1);
    assert!(found.iter().any(|f| f.file == "good/schema.haus" && f.code.is_some()), "{found:#?}");
    for wrapper in ["package.json", "Cargo.toml", "pyproject.toml"] {
        assert!(
            found.iter().any(|f| f.file == format!("good/{wrapper}")
                && f.code.as_deref() == Some("undeclared-package")
                && f.message.contains("@fixture/gone")),
            "{wrapper}: {found:#?}"
        );
    }
}

#[cfg(unix)]
#[test]
fn package_files_are_not_links() {
    let link = |file: &'static str| {
        move |dir: &Path| {
            let path = dir.join("good").join(file);
            let target = dir.join(format!("elsewhere-{file}"));
            fs::rename(&path, &target).unwrap();
            std::os::unix::fs::symlink(&target, &path).unwrap();
        }
    };
    error(link("schema.haus"), "package-path", "schema.haus", "symbolic link");
    error(link("package.json"), "package-path", "package.json", "symbolic link");
    error(link("Cargo.toml"), "package-path", "Cargo.toml", "symbolic link");
    error(link("pyproject.toml"), "package-path", "pyproject.toml", "symbolic link");
}

/// A wrapper that links to another file shows nothing of it, and one that is
/// a FIFO is refused rather than waited for; so is a FIFO where a workspace's
/// `Cargo.toml` or an ignore file would be.
#[cfg(unix)]
#[test]
fn wrappers_are_regular_files() {
    let fifo = |path: PathBuf| {
        let _ = fs::remove_file(&path);
        assert!(std::process::Command::new("mkfifo").arg(&path).status().unwrap().success());
    };
    let check = |dir: &Path| {
        let mut cmd = cargo_bin_cmd!("haus");
        cmd.current_dir(dir).args(["package", "check", "good"]).timeout(std::time::Duration::from_secs(20));
        let out = cmd.output().unwrap();
        (out.status.code(), String::from_utf8([out.stdout, out.stderr].concat()).unwrap())
    };
    for file in ["Cargo.toml", "pyproject.toml", "package.json"] {
        let dir = copy();
        fs::write(dir.path().join("secret.txt"), "API_TOKEN hunter2").unwrap();
        fs::remove_file(dir.path().join("good").join(file)).unwrap();
        std::os::unix::fs::symlink("../secret.txt", dir.path().join("good").join(file)).unwrap();
        let (code, text) = check(dir.path());
        assert_eq!(code, Some(1), "{text}");
        assert!(text.contains("package-path") && !text.contains("API_TOKEN"), "{file}: {text}");

        let dir = copy();
        fifo(dir.path().join("good").join(file));
        let (code, text) = check(dir.path());
        assert_eq!(code, Some(1), "{file}: {text}");
        assert!(text.contains("not a regular file"), "{file}: {text}");
    }
    let dir = copy();
    edit(dir.path(), "Cargo.toml", "version = \"1.0.0\"", "version.workspace = true");
    fifo(dir.path().join("Cargo.toml"));
    assert_eq!(check(dir.path()).0, Some(0));
}

// ── versions and names ──────────────────────────────────────

#[test]
fn every_wrapper_has_the_manifests_version() {
    let code = "package-version";
    error(|d| edit(d, "package.json", r#""version": "1.0.0""#, r#""version": "1.0.1""#), code, "package.json", "1.0.1");
    error(|d| edit(d, "Cargo.toml", r#"version = "1.0.0""#, r#"version = "1.1.0""#), code, "Cargo.toml", "1.1.0");
    error(
        |d| edit(d, "pyproject.toml", r#"version = "1.0.0""#, r#"version = "2.0.0""#),
        code,
        "pyproject.toml",
        "2.0.0",
    );
}

#[test]
fn npm_names_the_package_as_its_manifest() {
    error(
        |d| edit(d, "package.json", r#""name": "@fixture/good""#, r#""name": "@fixture/other""#),
        "package-name",
        "package.json",
        "names the package @fixture/other",
    );
}

#[test]
fn cargo_links_is_the_library_name() {
    error(
        |d| edit(d, "Cargo.toml", r#"links = "fixture_good""#, r#"links = "good""#),
        "package-crate",
        "Cargo.toml",
        "links",
    );
    error(|d| edit(d, "Cargo.toml", "links = \"fixture_good\"\n", ""), "package-crate", "Cargo.toml", "has no links");
}

#[test]
fn cargo_doesnt_rename_schema_packages() {
    error(
        |d| edit(d, "Cargo.toml", r#"fixture-base = { path"#, r#"base = { package = "fixture-base", path"#),
        "package-crate",
        "Cargo.toml",
        "renames the crate fixture-base to base",
    );
}

// ── no install scripts ──────────────────────────────────────

#[test]
fn npm_runs_nothing_when_installed() {
    error(
        |d| edit(d, "package.json", r#""test": "haus package check""#, r#""postinstall": "node setup.js""#),
        "package-install-script",
        "package.json",
        "postinstall",
    );
    error(
        |d| fs::write(d.join("good/binding.gyp"), "{}").unwrap(),
        "package-install-script",
        "binding.gyp",
        "node-gyp",
    );
}

// ── files shipped ───────────────────────────────────────────

#[test]
fn every_wrapper_ships_the_packages_files() {
    let shipped = "schema.haus is not shipped";
    error(|d| edit(d, "package.json", r#", "schema.haus"]"#, "]"), "package-files", "package.json", shipped);
    error(|d| edit(d, "Cargo.toml", r#", "schema.haus"]"#, "]"), "package-files", "Cargo.toml", shipped);
    error(
        |d| edit(d, "pyproject.toml", "\"schema.haus\" = \"fixture_good/schema.haus\"\n", ""),
        "package-files",
        "pyproject.toml",
        "schema.haus is not shipped",
    );
    // Without files, npm ships what .npmignore doesn't exclude.
    error(
        |d| {
            edit(d, "package.json", r#""files": ["package.haus", "schema.haus"],"#, "");
            fs::write(d.join("good/.npmignore"), "*.haus\n!package.haus\n").unwrap();
        },
        "package-files",
        "package.json",
        shipped,
    );
    // A build backend whose configuration isn't read: said, not failed.
    fails(
        |d| {
            edit(
                d,
                "pyproject.toml",
                r#"build-backend = "hatchling.build""#,
                r#"build-backend = "setuptools.build_meta""#,
            )
        },
        "warning",
        "package-files",
        "pyproject.toml",
        "setuptools.build_meta",
    );
}

// ── declared dependencies ───────────────────────────────────

#[test]
fn every_wrapper_declares_the_packages_the_schema_imports() {
    let code = "undeclared-package";
    error(
        |d| {
            edit(d, "package.json", r#""peerDependencies": { "@fixture/base": "^1.2.0" },"#, "");
            edit(d, "package.json", r#""devDependencies": { "@fixture/base": "file:../base" }"#, r#""private": false"#);
        },
        code,
        "package.json",
        "doesn't declare it",
    );
    // devDependencies aren't installed with the package.
    error(
        |d| edit(d, "package.json", r#""peerDependencies": { "@fixture/base": "^1.2.0" },"#, ""),
        code,
        "package.json",
        "only in devDependencies",
    );
    error(
        |d| edit(d, "Cargo.toml", "fixture-base = { path = \"../base\" }\n", ""),
        code,
        "Cargo.toml",
        "@fixture/base",
    );
    error(|d| edit(d, "pyproject.toml", r#", "fixture-base>=1.2,<2""#, ""), code, "pyproject.toml", "@fixture/base");
    // npm: a dependency rather than a peer dependency is allowed, and said.
    fails(
        |d| edit(d, "package.json", r#""peerDependencies""#, r#""dependencies""#),
        "warning",
        "undeclared-package",
        "package.json",
        "peerDependencies",
    );
    // A registry dependency might be the package: said, not failed.
    fails(
        |d| edit(d, "Cargo.toml", r#"fixture-base = { path = "../base" }"#, r#"fixture-base = "1.2""#),
        "warning",
        "undeclared-package",
        "Cargo.toml",
        "fixture-base",
    );
}

// ── rules ────────────────────────────────────────────────

#[test]
fn the_rules_load_and_their_examples_hold() {
    // rules.md §8: a rule that doesn't load, at its place in schema.haus.
    error(
        |d| edit(d, "schema.haus", "where Total(n): n > 0", "where Total(n): n * n > 0"),
        "rule-invalid",
        "schema.haus",
        "",
    );
    // rules.md §10: each example holds, else rule-example, at the example.
    error(|d| edit(d, "schema.haus", "ok  Total(0x10)", "ok  Total(0)"), "rule-example", "schema.haus", "ok example");
    error(
        |d| edit(d, "schema.haus", "bad Total(-1)", "bad Total(1)"),
        "rule-example",
        "schema.haus",
        "its rule accepts it",
    );
}

#[test]
fn a_manifest_with_the_rules_field_is_rejected() {
    // packages.md §4: the field rules of packages 0.2 is package-manifest, whatever its value.
    for rules in [r#"{ "Total": "positive" }"#, "{}", r#""positive""#] {
        let manifest = format!("{{ name: \"@fixture/good\", version: \"1.0.0\", rules: {rules} }}");
        error(
            |dir| fs::write(dir.join("good/package.haus"), manifest).unwrap(),
            "package-manifest",
            "package.haus",
            "the field rules",
        );
    }
}
// ── output and exit codes ───────────────────────────────────

#[test]
fn text_output() {
    let dir = copy();
    edit(dir.path(), "package.json", r#""version": "1.0.0""#, r#""version": "1.0.1""#);
    edit(dir.path(), "Cargo.toml", r#"links = "fixture_good""#, r#"links = "good""#);
    let (code, text) = run(dir.path(), &["--color", "never", "good"]);
    assert_eq!(code, 1);
    insta::assert_snapshot!(text);
}

#[test]
fn what_cant_be_checked_exits_with_2() {
    let (code, json) = run_json(&fixtures(), &["nowhere"]);
    assert_eq!(code, 2);
    assert!(str_of(&array(&json, "packages")[0], "error").is_some(), "{json:?}");
    let (code, json) = run_json(&fixtures(), &["--package", "nowhere", "good"]);
    assert_eq!(code, 2);
    assert_eq!(str_of(json.get("error").unwrap(), "code"), Some("import-not-found"));
    assert!(array(&json, "packages").is_empty());
}

/// Text of a package's files is shown escaped and cut, and a version only if it is one (spec §9, item 2).
#[test]
fn text_of_the_files_is_escaped_and_cut() {
    let evil = "\\u001b[2J\\u202e";
    let long = "x".repeat(100_000);
    let changes: [&dyn Fn(&Path); 9] = [
        &|d| edit(d, "package.json", r#""version": "1.0.0""#, &format!(r#""version": "1.0.0{evil}{long}""#)),
        &|d| edit(d, "Cargo.toml", r#"version = "1.0.0""#, &format!(r#"version = "{evil}{long}""#)),
        &|d| edit(d, "pyproject.toml", r#"version = "1.0.0""#, &format!(r#"version = "{evil}{long}""#)),
        &|d| edit(d, "package.json", "@fixture/good", &format!("@fixture/{evil}{long}")),
        &|d| edit(d, "Cargo.toml", r#"links = "fixture_good""#, &format!(r#"links = "{evil}{long}""#)),
        &|d| edit(d, "Cargo.toml", r#"name = "fixture_good""#, &format!(r#"name = "{evil}{long}""#)),
        &|d| edit(d, "Cargo.toml", "fixture-base = {", &format!(r#""{evil}{long}" = {{ package = "x{evil}{long}","#)),
        &|d| edit(d, "pyproject.toml", "hatchling.build", &format!("{evil}{long}")),
        &|d| {
            let many: String = (0..5000).map(|i| format!("\"{evil}{i}\" = \"1\"\n")).collect();
            edit(d, "Cargo.toml", "fixture-base = { path = \"../base\" }\n", &many);
        },
    ];
    for (i, change) in changes.iter().enumerate() {
        let dir = copy();
        change(dir.path());
        let (_, json) = run_json(dir.path(), &["good"]);
        let found = found(&json);
        assert!(!found.is_empty(), "{i}");
        for f in found {
            assert!(!f.message.contains(['\u{1b}', '\u{202e}']), "{i}: {}", f.message);
            assert!(f.message.chars().count() < 1000, "{i}: {} characters", f.message.chars().count());
        }
        let (_, text) = run(dir.path(), &["--color", "never", "good"]);
        assert!(!text.contains(['\u{1b}', '\u{202e}']), "{i}: {text}");
    }
}

#[test]
fn the_examples_that_dont_hold_stop_at_the_cap() {
    let dir = copy();
    edit(dir.path(), "schema.haus", "bad Total(-1)", &"bad Total(1)\n  ".repeat(300));
    let (code, json) = run_json(dir.path(), &["good"]);
    assert_eq!((code, found(&json).len()), (1, 200));
    assert_eq!(array(&json, "packages")[0].get("stopped"), Some(&Json::Bool(true)));
    let (_, text) = run(dir.path(), &["--color", "never", "good"]);
    assert!(text.contains("note: good: stopped after 200 errors; there may be more"), "{text}");
}
