//! The package suite's rules (test-suite/packages/rules.haus; packages.md
//! §3, §4, §6), run with the official packages built in as the `haus`
//! command has them: read the packages a case gives (by directory and in
//! folders) and the schema's files, then compile them with the official
//! packages, whose rules are in their schemas.

use haus::Value;
use haus_schema::{Package, Schema, Sources, read_folder};
use std::fs;
use std::path::Path;

fn suite() -> String {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test-suite/packages/rules.haus");
    fs::read_to_string(path).unwrap()
}

fn string(v: &Value) -> &str {
    v.as_str().unwrap_or_else(|| panic!("not a string: {v:?}"))
}

fn strings(v: Option<&Value>) -> Vec<String> {
    v.and_then(Value::as_array).map(|items| items.iter().map(|s| string(s).to_owned()).collect()).unwrap_or_default()
}

/// A symbolic link at `path` to `target`, relative to the link's directory,
/// as `ln -s`. On Windows a link to a directory must be made as one, and the
/// target is written with `\`.
fn symlink(target: &str, path: &Path) -> std::io::Result<()> {
    #[cfg(unix)]
    return std::os::unix::fs::symlink(target, path);
    #[cfg(windows)]
    {
        let target = target.replace('/', "\\");
        if path.parent().unwrap().join(&target).is_dir() {
            std::os::windows::fs::symlink_dir(target, path)
        } else {
            std::os::windows::fs::symlink_file(target, path)
        }
    }
}

/// Writes the case's file tree into `dir`: `File`, `Package` and `Link` entries.
fn write_tree(dir: &Path, files: &[Value]) {
    let (links, others): (Vec<&Value>, Vec<&Value>) =
        files.iter().partition(|e| e.as_variant().is_some_and(|(tag, _)| tag == "Link"));
    for entry in others.into_iter().chain(links) {
        let (tag, args) = entry.as_variant().expect("an entry");
        let at = |p: &Value| {
            let path = dir.join(string(p));
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            path
        };
        match (tag.as_str(), args) {
            ("File", [path, text]) => fs::write(at(path), string(text)).unwrap(),
            ("Package", [path, name, version, schema]) => {
                let dir = at(path);
                fs::create_dir_all(&dir).unwrap();
                let manifest = format!("{{ name: \"{}\", version: \"{}\" }}", string(name), string(version));
                fs::write(dir.join("package.haus"), manifest).unwrap();
                fs::write(dir.join("schema.haus"), string(schema)).unwrap();
            }
            ("Link", [path, target]) => symlink(string(target), &at(path)).unwrap(),
            other => panic!("an entry this runner doesn't write: {other:?}"),
        }
    }
}

/// The official packages, as the command has them built in.
fn official() -> Vec<Package> {
    [
        (haus_money::MANIFEST, haus_money::SCHEMA),
        (haus_geo::MANIFEST, haus_geo::SCHEMA),
        (haus_net::MANIFEST, haus_net::SCHEMA),
    ]
    .map(|(manifest, schema)| Package::make(manifest, schema).unwrap())
    .into()
}

/// The case compiled: the packages the schema reaches (`name@version`, sorted), or the error.
fn run(case: &Value) -> Result<Vec<String>, haus_schema::Error> {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().canonicalize().unwrap();
    write_tree(&dir, case.get("files").and_then(Value::as_array).expect("files"));
    let mode = case.get("mode").and_then(Value::as_variant).expect("a mode");
    let field = |name: &str| mode.1.first().and_then(|r| r.get(name));
    // Read: the packages given by their directory, then those in folders.
    let mut given: Vec<Package> =
        strings(field("packages")).iter().map(|p| Package::read(dir.join(p))).collect::<Result<_, _>>()?;
    let mut skipped = vec![];
    for folder in strings(field("folders")) {
        let read = read_folder(dir.join(folder))?;
        given.extend(read.packages);
        skipped.extend(read.skipped);
    }
    let sources = Sources::read(dir.join(string(case.get("root").expect("a root"))))?
        .with_packages(official())?
        .with_packages(given)?;
    // A subdirectory of a folder whose manifest breaks the rules is skipped
    // (packages.md §2); as the command does, an import not found names it.
    let schema = Schema::compile(&sources).map_err(|e| match (e.code(), skipped.is_empty()) {
        (Some(haus::ErrorCode::ImportNotFound), false) => {
            let named: Vec<String> = skipped.iter().map(|(dir, why)| format!("{dir} ({})", why.reason())).collect();
            let reason = format!("{} (packages skipped in the folders given: {})", e.reason(), named.join(", "));
            haus_schema::Error::new(haus::ErrorCode::ImportNotFound, reason)
        }
        _ => e,
    })?;
    let mut reached: Vec<String> = schema.packages().iter().map(|p| format!("{}@{}", p.name, p.version)).collect();
    reached.sort();
    Ok(reached)
}

#[test]
fn rules_suite() {
    let cases: Vec<Value> = haus::parse(&suite())
        .unwrap()
        .into_iter()
        .map(|entry| match entry.as_variant() {
            Some((tag, [fields])) if tag == "Case" => fields.clone(),
            _ => panic!("every entry is Case {{ … }}"),
        })
        .collect();
    let mut failures = vec![];
    for case in &cases {
        let name = case.get("name").map(string).unwrap_or("?");
        let expect = case.get("expect").and_then(Value::as_variant).expect("an expect");
        let fields = expect.1.first();
        let got = run(case);
        let failure = match (expect.0.as_str(), got) {
            ("Ok", Ok(reached)) if reached == strings(fields.and_then(|f| f.get("packages"))) => None,
            ("Ok", Ok(reached)) => Some(format!("reached {reached:?}")),
            ("Ok", Err(e)) => Some(format!("failed: {e}")),
            ("Err", Ok(reached)) => Some(format!("compiled, reaching {reached:?}")),
            ("Err", Err(e)) => {
                let code = fields.and_then(|f| f.get("code")).map(string).unwrap_or_default();
                let message = e.to_string().replace('\\', "/");
                let missing: Vec<String> = strings(fields.and_then(|f| f.get("mentions")))
                    .into_iter()
                    .filter(|m| !message.contains(m.as_str()))
                    .collect();
                let shown: Vec<String> = strings(fields.and_then(|f| f.get("hides")))
                    .into_iter()
                    .filter(|h| message.contains(h.as_str()))
                    .collect();
                match (e.code().map(|c| c.as_str()) == Some(code), missing.is_empty(), shown.is_empty()) {
                    (false, _, _) => Some(format!("failed with {:?}, expected {code}: {message}", e.code())),
                    (true, true, true) => None,
                    _ => Some(format!("{message}: doesn't mention {missing:?}, or shows {shown:?}")),
                }
            }
            (other, _) => Some(format!("an expect this runner doesn't know: {other}")),
        };
        failures.extend(failure.map(|why| format!("{name}: {why}")));
    }
    assert!(failures.is_empty(), "{} of {} cases fail:\n{}", failures.len(), cases.len(), failures.join("\n"));
    // A lower bound, so that a new shared case needs no change here.
    assert!(cases.len() >= 20, "only {} cases", cases.len());
    println!("rules suite: {} cases passed", cases.len());
}
