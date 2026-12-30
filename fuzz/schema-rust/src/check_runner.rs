//! The schema and all-errors fuzzers' runner for haus-fmt-schema's runtime checker
//! (fuzz/README.md):
//! - `check_runner FILE`: reads lines `SUITE TYPE HEX` (a value's haus text as
//!   hex-encoded UTF-8), decodes the value with the type of the schema file
//!   `SUITE` (test-suite/schema or fuzz/schema) by `Schema::decode`, and prints
//!   one line each: `ok <canonical form>`, or `err <place> <code> <reason>`.
//! - `check_runner --all-errors FILE`: reads lines `SUITE TYPE MODE HEX`
//!   (`MODE` is `all` or `first`, `HEX` is raw bytes), checks with
//!   `Schema::check_bytes_report`, and prints `ok [...]` (JSON array of issues).

use haus_schema::{CheckOptions, Schema, Severity};
use std::collections::HashMap;
use std::fmt::Write as _;
use std::io::{BufWriter, Write};
use std::path::Path;
use std::{env, fs};

fn unhex(hex: &str) -> Vec<u8> {
    let digit = |c: u8| if c.is_ascii_digit() { c - b'0' } else { c - b'a' + 10 };
    hex.as_bytes().chunks(2).map(|p| digit(p[0]) * 16 + digit(p[1])).collect()
}

/// The schema files of the fuzzer, by suite name; one that doesn't load is its error.
fn schemas(
    dirs: &[&str],
    skip_many: bool,
) -> Result<HashMap<String, Result<Schema, String>>, Box<dyn std::error::Error>> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let mut out = HashMap::new();
    for dir in dirs {
        for entry in fs::read_dir(root.join(dir))? {
            let path = entry?.path();
            let file = path.file_name().unwrap_or_default().to_string_lossy().into_owned();
            if let Some(name) = file.strip_suffix(".schema.haus") {
                if skip_many && name == "many-types" {
                    continue;
                }
                out.insert(name.to_owned(), Schema::parse(&fs::read_to_string(&path)?).map_err(|e| e.to_string()));
            }
        }
    }
    Ok(out)
}

/// The schema files the lines name by a path from test-suite/schema (a SUITE
/// with a slash), as the timing suite's matrix does (fuzz/README.md, "The scaling matrix").
fn add_paths(schemas: &mut HashMap<String, Result<Schema, String>>, text: &str) -> std::io::Result<()> {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test-suite/schema");
    for suite in text.lines().filter_map(|l| l.split(' ').next()).filter(|s| s.contains('/')) {
        if !schemas.contains_key(suite) {
            let file = fs::read_to_string(dir.join(format!("{suite}.schema.haus")))?;
            schemas.insert(suite.to_owned(), Schema::parse(&file).map_err(|e| e.to_string()));
        }
    }
    Ok(())
}

fn one_line(s: &str) -> String {
    s.replace(['\n', '\r'], " ")
}

fn json_str(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 || c == '\x7f' => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn line(schemas: &HashMap<String, Result<Schema, String>>, text: &str) -> String {
    let parts: Vec<&str> = text.split(' ').collect();
    let [suite, ty, hex] = parts.as_slice() else { return "err $ - bad line".into() };
    let schema = match schemas.get(*suite) {
        None => return format!("crash no schema {suite}"),
        Some(Err(e)) => return format!("err $ - the schema is rejected: {}", one_line(e)),
        Some(Ok(schema)) => schema,
    };
    if schema.definition(ty).is_none() {
        return format!("crash no type {suite}.{ty}");
    }
    let value = match haus::parse_bytes(&unhex(hex)) {
        Ok(mut vs) if vs.len() == 1 => vs.remove(0),
        _ => return "err $ - not a single value".into(),
    };
    match schema.decode(ty, &value) {
        Ok(decoded) => format!("ok {}", haus::canonical(&decoded.reveal())),
        Err(e) => format!("err {} {} {}", e.path_string(), e.code, one_line(&e.message)),
    }
}

fn all_errors_line(schemas: &HashMap<String, Result<Schema, String>>, text: &str) -> String {
    let parts: Vec<&str> = text.split(' ').collect();
    let [suite, ty, mode, hex] = parts.as_slice() else { return "crash bad line".into() };
    let first = match *mode {
        "all" => false,
        "first" => true,
        _ => return format!("crash bad mode {mode}"),
    };
    let schema = match schemas.get(*suite) {
        None => return format!("crash no schema {suite}"),
        Some(Err(e)) => return format!("crash schema rejected: {}", one_line(e)),
        Some(Ok(schema)) => schema,
    };
    if schema.definition(ty).is_none() {
        return format!("crash no type {suite}.{ty}");
    }
    let bytes = unhex(hex);
    let report = schema.check_bytes_report(ty, &bytes, &CheckOptions { first, ..CheckOptions::default() });
    let mut out = String::from("ok [");
    for (idx, issue) in report.issues.iter().enumerate() {
        if idx > 0 {
            out.push(',');
        }
        if let Some(e) = issue.syntax() {
            let _ = write!(
                out,
                r#"{{"kind":"syntax","code":{},"place":"","line":{},"column":{}}}"#,
                json_str(&e.code.to_string()),
                e.line,
                e.column
            );
        } else {
            let kind = match issue.severity {
                Severity::Hint => "hint",
                Severity::Error => "error",
            };
            let _ = write!(
                out,
                r#"{{"kind":"{kind}","code":{},"place":{},"line":0,"column":0}}"#,
                json_str(&issue.code.to_string()),
                json_str(&issue.path_string())
            );
        }
    }
    out.push(']');
    out
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = env::args().skip(1).collect();
    let (all_errors, file) = match args.as_slice() {
        [flag, file] if flag == "--all-errors" => (true, file.as_str()),
        [file] => (false, file.as_str()),
        _ => return Err("usage: check_runner [--all-errors] FILE".into()),
    };
    let mut schemas = if all_errors {
        schemas(
            &["../../test-suite/schema", "../schema", "../../test-suite/stream", "../../test-suite/rules/schemas"],
            true,
        )?
    } else {
        schemas(&["../../test-suite/schema", "../schema"], false)?
    };
    let text = fs::read_to_string(file)?;
    add_paths(&mut schemas, &text)?;
    let mut out = BufWriter::new(std::io::stdout().lock());
    for l in text.lines().filter(|l| !l.is_empty()) {
        let res = if all_errors { all_errors_line(&schemas, l) } else { line(&schemas, l) };
        writeln!(out, "{res}")?;
    }
    Ok(())
}
