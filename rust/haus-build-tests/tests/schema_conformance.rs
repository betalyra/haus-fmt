//! The schema conformance suite (test-suite/schema, spec §15), run on the
//! code haus-fmt-build generates for its schemas (see build.rs).
//!
//! Each case is `Ok { type, input, output? }` or `Err { type, input, code, path, hides? }`.
//! Ok: decoding `input` with `type` succeeds, and encoding the result gives a
//! value equal to `output` (or `input`). Err: decoding fails with the error
//! code `code` (spec §17) at the place `path` (spec §15, compared as text). Every case runs on each schema twice: as written,
//! and without its attributes, which must not change any result.
//!
//! `invalid/*.schema.haus` must be rejected by haus-fmt-build (spec §14),
//! with the code in `invalid/NAME.error`.

// The suite has types nested 300 deep, more than rustc follows by default.
#![recursion_limit = "1024"]

// `Unused` of compiled.schema.haus has no instance: made by itself it would be too many `Secret`s.
#[allow(dead_code)]
mod suite {
    include!(concat!(env!("OUT_DIR"), "/schema_suite.rs"));
}

use haus::{Value, canonical};
use std::fs;
use std::path::Path;

/// A case: whether it should decode, the type, the input, and the expected output.
struct Case {
    ok: bool,
    ty: String,
    input: Value,
    output: Value,
    /// For an `Err`, the code it fails with.
    code: String,
    /// For an `Err`, where it fails: `$.items[2].price`.
    path: String,
    /// For an `Ok`, the places of its secrets: encoding without revealing
    /// secrets fails with `cannot-encode` at one of them (spec §15).
    secrets: Vec<String>,
    /// For an `Err`, texts that no part of the error may show: a secret, or
    /// a raw control character.
    hides: Vec<String>,
}

impl Case {
    /// A case from its value in a `.cases.haus` file.
    fn parse(v: &Value) -> Result<Case, String> {
        let (ok, fields) = match v {
            Value::Variant { tag, args } if tag == "Ok" || tag == "Err" => match args.as_slice() {
                [fields @ Value::Record(_)] => (tag == "Ok", fields),
                _ => return Err(format!("not a case: {}", canonical(v))),
            },
            _ => return Err(format!("not a case: {}", canonical(v))),
        };
        match (fields.get("type"), fields.get("input")) {
            (Some(Value::String(ty)), Some(input)) => Ok(Case {
                ok,
                ty: ty.to_string(),
                input: input.clone(),
                output: fields.get("output").unwrap_or(input).clone(),
                code: match fields.get("code") {
                    Some(Value::String(code)) => code.to_string(),
                    _ if ok => String::new(),
                    _ => return Err(format!("an Err case without a code: {}", canonical(v))),
                },
                path: match fields.get("path") {
                    Some(Value::String(path)) => path.to_string(),
                    _ if ok => String::new(),
                    _ => return Err(format!("an Err case without a path: {}", canonical(v))),
                },
                hides: match fields.get("hides") {
                    Some(Value::Array(texts)) => texts.iter().filter_map(|t| t.as_str()).map(str::to_owned).collect(),
                    _ => vec![],
                },
                secrets: match fields.get("secrets") {
                    Some(Value::Array(places)) => places.iter().filter_map(|p| p.as_str()).map(str::to_owned).collect(),
                    _ => vec![],
                },
            }),
            _ => Err(format!("not a case: {}", canonical(v))),
        }
    }

    /// `Ok F64 1.0`.
    fn name(&self) -> String {
        format!("{} {} {}", if self.ok { "Ok" } else { "Err" }, self.ty, canonical(&self.input))
    }

    /// Runs the case on the schema `file` (without its attributes if `bare`):
    /// None if it passes, what went wrong otherwise.
    fn failure(&self, file: &str, bare: bool) -> Option<String> {
        let Some(result) = suite::roundtrip(file, &self.ty, &self.input, bare) else {
            return Some(format!("no type {}", self.ty));
        };
        match (self.ok, result) {
            (true, Ok((encoded, _))) if canonical(&encoded) != canonical(&self.output) => {
                Some(format!("encoded as {}, expected {}", canonical(&encoded), canonical(&self.output)))
            }
            // Without revealSecrets: refused at one of its secrets, or encoded as with it.
            (true, Ok((_, None))) if self.secrets.is_empty() => None,
            (true, Ok((_, None))) => Some(format!("encoded without revealing its secrets at {:?}", self.secrets)),
            (true, Ok((_, Some((code, place))))) if self.secrets.is_empty() => {
                Some(format!("can't be encoded without revealSecrets: {code} at {place}"))
            }
            (true, Ok((_, Some((code, place))))) => {
                match code == haus::ErrorCode::CannotEncode && self.secrets.contains(&place) {
                    true => None,
                    false => Some(format!("refused with {code} at {place}, expected a secret at {:?}", self.secrets)),
                }
            }
            (true, Err(e)) => Some(format!("failed to decode: {e}")),
            (false, Ok((encoded, _))) => {
                Some(format!("decoded, expected an error (encoded as {})", canonical(&encoded)))
            }
            (false, Err(e)) if e.code.as_str() != self.code => {
                Some(format!("fails with {} ({e}), expected {}", e.code, self.code))
            }
            (false, Err(e)) if e.whole_place() != self.path => {
                Some(format!("fails at {} ({e}), expected {}", e.whole_place(), self.path))
            }
            (false, Err(e)) => shown(&e, &self.hides),
        }
    }
}

/// What of `hides` a part of the error shows: its message, what it found, its hint or its place.
fn shown(e: &haus::DecodeError, hides: &[String]) -> Option<String> {
    let parts = [e.to_string(), e.found().unwrap_or_default().to_owned(), e.hint().to_owned(), e.place()];
    let shown = hides.iter().find(|h| parts.iter().any(|part| part.contains(h.as_str())))?;
    Some(format!("{e} shows {shown:?}"))
}

#[test]
fn schema_conformance() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test-suite/schema");
    assert!(!suite::FILES.is_empty(), "no schemas in {}", dir.display());
    let (count, failures) = suite::FILES.iter().fold((0, vec![]), |(count, mut failures), file| {
        let path = dir.join(format!("{file}.cases.haus"));
        let text = fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
        let values = haus::parse(&text).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
        let cases: Vec<Case> =
            values.iter().map(Case::parse).collect::<Result<_, _>>().unwrap_or_else(|e| panic!("{file}: {e}"));
        for (bare, label) in [(false, ""), (true, " (without attributes)")] {
            failures.extend(cases.iter().filter_map(|c| {
                c.failure(file, bare).map(|why| format!("{file}.cases.haus{label}: {}: {why}", c.name()))
            }));
        }
        (count + cases.len(), failures)
    });
    assert!(failures.is_empty(), "{} of {count} cases failed:\n{}", failures.len(), failures.join("\n"));
}

#[test]
fn invalid_schemas_are_rejected() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test-suite/schema/invalid");
    let mut paths: Vec<_> = fs::read_dir(&dir)
        .unwrap_or_else(|e| panic!("{}: {e}", dir.display()))
        .map(|e| e.unwrap().path())
        .filter(|p| p.to_string_lossy().ends_with(".schema.haus"))
        .collect();
    paths.sort();
    assert!(!paths.is_empty(), "no schemas in {}", dir.display());
    let none = haus_build::Packages::none();
    let failures: Vec<String> = paths
        .iter()
        .flat_map(|path| {
            let name = path.file_name().unwrap().to_string_lossy().into_owned();
            let expected = fs::read_to_string(path.with_extension("").with_extension("error")).unwrap();
            let expected = expected.trim();
            // The generators take text: a file that isn't UTF-8 is rejected when it
            // is read (`invalid-utf8`, checked by haus-fmt-schema's own suite).
            let Ok(text) = String::from_utf8(fs::read(path).unwrap()) else {
                return (expected != "invalid-utf8")
                    .then(|| format!("{name}: not UTF-8, expected {expected}"))
                    .into_iter()
                    .collect::<Vec<_>>();
            };
            let why = |what: &str, result: Result<String, haus_build::Error>| match result {
                Ok(_) => Some(format!("{name} ({what}): accepted")),
                Err(e) if e.code().map(|c| c.as_str()) != Some(expected) => {
                    Some(format!("{name} ({what}): {:?} ({e}), expected {expected}", e.code()))
                }
                Err(_) => None,
            };
            let rust = why("Rust", haus_build::generate(&text, "suite/invalid", &[], &none));
            let roc = why("Roc", haus_build::roc::generate(&text, "Invalid", "suite/invalid", &[], &none));
            [rust, roc].into_iter().flatten().collect::<Vec<_>>()
        })
        .collect();
    assert!(failures.is_empty(), "invalid schemas:\n{}", failures.join("\n"));
}
