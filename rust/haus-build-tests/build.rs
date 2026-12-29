//! Generates the Rust types for features.schema.haus, and for every schema of
//! the schema conformance suite (test-suite/schema, spec §15) a module with a
//! `roundtrip` function: decode a value with a type named by a string, then
//! encode the result. Each schema is also compiled without its attributes,
//! as `<name>::bare`, which must give the same results (attributes don't
//! matter, spec §15). tests/schema_conformance.rs runs the cases with both.
//!
//! For the JSON suite (test-suite/json, spec §16.3) it generates the types of
//! schema-based.schema.haus, with `write` and `read`: a value decoded with a
//! type written as schema-based JSON, and schema-based JSON read with a type
//! and encoded.
//! tests/json_conformance.rs runs its cases.
//!
//! For the typed streams of the stream suite (test-suite/stream, spec §15
//! "Streams") it generates the types of typed.schema.haus:
//! tests/stream_suite.rs decodes its cases' texts with them.
//!
//! app/main/order.schema.haus is an application's schema split into files
//! (relative imports, `../`, two common.schema.haus): tests/files.rs uses
//! its types, without and with a codec for a type of an imported file.
//!
//! shop.schema.haus imports schema packages (packages/): tests/packages.rs
//! uses its types, without and with a codec for a type that the packages'
//! types contain (the codec closure, spec §13.4).
//!
//! lang.schema.haus has rules in the rule language (spec/rules.md), one in
//! an imported file: tests/rule_language.rs decodes and encodes with its types.
//! spreads.schema.haus has the members that spreads copy: tests/spreads.rs.
//! labels/ has a `< >` without and with a rule: tests/labels.rs.
//!
//! travel.schema.haus uses a package (packages/travel) that uses the
//! official packages: tests/rules.rs uses its types with the codecs of
//! their crates (`haus_money::MoneyCodec`, `haus_geo::LatLngCodec`, …), and
//! looser.schema.haus with the money crate's codec for Money and a looser
//! one of its own for Currency, and reshaped.schema.haus with codecs of its
//! own for LatLng inside the geo package's BBox (one that gives another host
//! value, and one that changes the value).
//!
//! deep.schema.haus has types with rules nested in types with rules, and
//! forest.schema.haus uses a package's (packages/forest), each without and
//! with a codec inside (deep.schema.haus also with one whose base has a
//! hand-written `Decode`): tests/deep_rules.rs decodes them nested deep.
//!
//! nested.schema.haus has a type that nests in every way a type can:
//! tests/deep_payload.rs reads and writes large values with it at 200 levels.
//! levels.schema.haus has every way a value holds another one: tests/levels.rs
//! reads JSON at the depth limit with it.

use std::path::{Path, PathBuf};
use std::{env, fs};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Its cases without a schema-based JSON form (`_tag`, `_args`) are there on purpose: no warnings.
    haus_build::Config::new().quiet().compile("features.schema.haus")?;
    haus_build::Config::new().compile_as("app/main/order.schema.haus", "app")?;
    // A type of the app's own files, by its name in the schema (its id is ./app/shared/money#Money).
    haus_build::Config::new()
        .codec_for("Money", "crate::Cents")
        .compile_as("app/main/order.schema.haus", "app_typed")?;
    haus_build::Config::new().compile_as("shop.schema.haus", "shop")?;
    haus_build::Config::new().compile_as("lang.schema.haus", "lang")?;
    haus_build::Config::new().compile_as("spreads.schema.haus", "spreads")?;
    haus_build::Config::new().compile_as("labels/plain.schema.haus", "labels_plain")?;
    haus_build::Config::new().compile_as("labels/ruled.schema.haus", "labels_ruled")?;
    haus_build::Config::new()
        .codec("@haus-test/money@1#Money", "crate::Cents")
        .compile_as("shop.schema.haus", "shop_typed")?;
    haus_build::Config::new()
        .codec("@haus-fmt/money@1#Money", "haus_money::MoneyCodec")
        .codec("@haus-fmt/money@1#Currency", "haus_money::CurrencyCodec")
        .codec("@haus-fmt/geo@1#LatLng", "haus_geo::LatLngCodec")
        .codec("@haus-fmt/geo@1#BBox", "haus_geo::BBoxCodec")
        .compile_as("travel.schema.haus", "travel")?;
    haus_build::Config::new()
        .codec("@haus-fmt/money@1#Money", "haus_money::MoneyCodec")
        .codec("@haus-fmt/money@1#Currency", "crate::LooseCurrency")
        .compile_as("looser.schema.haus", "looser")?;
    haus_build::Config::new()
        .codec("@haus-fmt/geo@1#LatLng", "crate::WrappedLatLng")
        .compile_as("reshaped.schema.haus", "reshaped")?;
    haus_build::Config::new()
        .codec("@haus-fmt/geo@1#LatLng", "crate::MirroredLatLng")
        .compile_as("reshaped.schema.haus", "mirrored")?;

    haus_build::Config::new().compile_as("deep.schema.haus", "deep")?;
    haus_build::Config::new().codec("prelude#Int64", "crate::Counted").compile_as("deep.schema.haus", "deep_coded")?;
    haus_build::Config::new().codec("prelude#Int64", "crate::ByHand").compile_as("deep.schema.haus", "deep_by_hand")?;
    haus_build::Config::new().compile_as("forest.schema.haus", "forest")?;
    haus_build::Config::new()
        .codec("@haus-test/forest@1#Price", "crate::CountedPrice")
        .compile_as("forest.schema.haus", "forest_coded")?;
    haus_build::Config::new().compile_as("nested.schema.haus", "nested")?;
    // A case without a schema-based JSON form is there on purpose: no warnings.
    haus_build::Config::new().quiet().compile_as("levels.schema.haus", "levels")?;

    let suite = Path::new(&env::var("CARGO_MANIFEST_DIR")?).join("../../test-suite/schema");
    println!("cargo::rerun-if-changed={}", suite.display());
    let mut schemas: Vec<PathBuf> = fs::read_dir(&suite)?
        .map(|e| e.map(|e| e.path()))
        .collect::<Result<Vec<_>, _>>()?
        .into_iter()
        .filter(|p| p.to_string_lossy().ends_with(".schema.haus"))
        .collect();
    schemas.sort();

    let names: Vec<String> = schemas.iter().map(|p| suite_name(p)).collect();
    let modules = schemas
        .iter()
        .zip(&names)
        .map(|(path, name)| {
            // The suite uses attributes this version doesn't define on purpose: no warnings.
            haus_build::Config::new().quiet().compile_as(path, &format!("suite_{name}"))?;
            haus_build::Config::new().quiet().without_attributes().compile_as(path, &format!("suite_{name}_bare"))?;
            Ok(module(name, &fs::read_to_string(path)?))
        })
        .collect::<Result<Vec<_>, Box<dyn std::error::Error>>>()?;
    let code = format!("{}{}", dispatch(&names), modules.concat());
    fs::write(Path::new(&env::var("OUT_DIR")?).join("schema_suite.rs"), code)?;

    let schema_based = suite.join("../json/schema-based.schema.haus");
    haus_build::Config::new().compile_as(&schema_based, "suite_json_schema_based")?;
    let module = json_module(&fs::read_to_string(&schema_based)?);
    fs::write(Path::new(&env::var("OUT_DIR")?).join("json_suite.rs"), module)?;

    let typed = suite.join("../stream/typed.schema.haus");
    println!("cargo::rerun-if-changed={}", typed.display());
    haus_build::Config::new().compile_as(&typed, "suite_stream_typed")?;
    Ok(())
}

/// `pub mod schema_based { <generated types> pub fn write(…) pub fn read(…) }`.
fn json_module(text: &str) -> String {
    let arms = |f: &str| -> String {
        definitions(text).iter().map(|t| format!("            {t:?} => {f}::<{t}>(x),\n")).collect()
    };
    let (write, read) = (arms("write_as"), arms("read_as"));
    format!(
        r#"/// The types of test-suite/json/schema-based.schema.haus.
pub mod schema_based {{
    include!(concat!(env!("OUT_DIR"), "/suite_json_schema_based.rs"));

    /// Written with revealSecrets, and the code and place of the error of
    /// writing it without (spec §15, "Encoding a secret").
    pub type Written = (String, Option<(::haus::ErrorCode, String)>);

    /// Why there is no JSON.
    pub enum Unwritten {{
        Input(::haus::DecodeError),
        Value(::haus::EncodeError),
    }}

    fn write_as<T: ::haus::Decode + ::haus::ToJson>(v: &::haus::Value) -> Result<Written, Unwritten> {{
        let x = T::decode(v).map_err(Unwritten::Input)?;
        let revealing = ::haus::Encoder::default().reveal_secrets();
        let json = ::haus::json::to_string_with(&x, revealing).map_err(Unwritten::Value)?;
        Ok((json, ::haus::json::to_string(&x).err().map(|e| (e.code, e.place()))))
    }}

    fn read_as<T: ::haus::FromJson + ::haus::Encode>(json: &str) -> Result<::haus::Value, ::haus::Error> {{
        let x = ::haus::json::from_str::<T>(json)?;
        Ok(::haus::Encode::encode_with(&x, ::haus::Encoder::default().reveal_secrets())?)
    }}

    /// Decode `x` with the type `ty`, and write the result as schema-based JSON;
    /// None if there is no such type.
    pub fn write(ty: &str, x: &::haus::Value) -> Option<Result<Written, Unwritten>> {{
        Some(match ty {{
{write}            _ => return None,
        }})
    }}

    /// Read the schema-based JSON `x` with the type `ty`, and encode the result;
    /// None if there is no such type.
    pub fn read(ty: &str, x: &str) -> Option<Result<::haus::Value, ::haus::Error>> {{
        Some(match ty {{
{read}            _ => return None,
        }})
    }}
}}
"#
    )
}

/// `numbers` for `numbers.schema.haus`.
fn suite_name(path: &Path) -> String {
    let file = path.file_name().unwrap_or_default().to_string_lossy();
    file.trim_end_matches(".schema.haus").to_owned()
}

/// The Rust name of a suite file's module: `many_types` for `many-types`.
fn ident(name: &str) -> String {
    name.replace('-', "_")
}

/// The names of a schema's non-generic definitions: `type Name = …` at the
/// start of a line, leaving out streams (which have no Rust type).
fn definitions(text: &str) -> Vec<&str> {
    text.lines()
        .filter_map(|line| line.strip_prefix("type "))
        .filter_map(|def| def.split_once('='))
        .filter(|(_, ty)| !ty.trim_start().starts_with("Stream "))
        .map(|(name, _)| name.trim())
        .filter(|name| !name.is_empty() && !name.contains(char::is_whitespace))
        .collect()
}

/// The suite's files, and `roundtrip` by file name.
fn dispatch(names: &[String]) -> String {
    let files = names.iter().map(|n| format!("{n:?}")).collect::<Vec<_>>().join(", ");
    let arms: String = names
        .iter()
        .map(|n| {
            let m = ident(n);
            format!("        {n:?} if bare => {m}::bare::roundtrip(ty, v),\n        {n:?} => {m}::roundtrip(ty, v),\n")
        })
        .collect();
    format!(
        r#"/// The suite's schema files: `numbers` for numbers.schema.haus.
pub const FILES: &[&str] = &[{files}];

/// Encoded with revealSecrets, and the code and place of the error of
/// encoding without (spec §15, "Encoding a secret").
pub type Encoded = (::haus::Value, Option<(::haus::ErrorCode, String)>);

/// Decode `v` with the type `ty` of the schema `file` (without its attributes
/// if `bare`), then encode the result; None if there is no such type.
pub fn roundtrip(file: &str, ty: &str, v: &::haus::Value, bare: bool) -> Option<Result<Encoded, ::haus::DecodeError>> {{
    match file {{
{arms}        _ => None,
    }}
}}

"#
    )
}

/// `pub mod <name> { <generated types> pub fn roundtrip(…) pub mod bare { … } }`.
fn module(name: &str, text: &str) -> String {
    // In parts of at most 256 types each: one match of 20,000 arms
    // (many-types.schema.haus) overflows rustc's stack.
    let defs = definitions(text);
    let parts: Vec<String> = defs
        .chunks(256)
        .enumerate()
        .map(|(i, part)| {
            let arms: String = part
                .iter()
                .map(|t| format!("            {t:?} => <{t} as ::haus::Decode>::decode(v).and_then(|x| encode(&x)),\n"))
                .collect();
            format!(
                r#"    #[allow(deprecated)]
    fn roundtrip_{i}(ty: &str, v: &::haus::Value) -> Option<Result<crate::suite::Encoded, ::haus::DecodeError>> {{
        Some(match ty {{
{arms}            _ => return None,
        }})
    }}
"#
            )
        })
        .collect();
    let calls: String = (0..parts.len()).map(|i| format!(".or_else(|| roundtrip_{i}(ty, v))")).collect();
    let parts = parts.concat();
    let roundtrip = format!(
        r#"    /// Encode a decoded value again, with revealSecrets (an error says so,
    /// as a decode error), and the error of encoding it without.
    #[allow(dead_code)]
    fn encode<T: ::haus::Encode>(x: &T) -> Result<crate::suite::Encoded, ::haus::DecodeError> {{
        let revealing = ::haus::Encoder::default().reveal_secrets();
        let again = |e: ::haus::EncodeError| ::haus::DecodeError::new(e.code, format!("can't encode it again: {{e}}"));
        let value = ::haus::Encode::encode_with(x, revealing).map_err(again)?;
        Ok((value, ::haus::Encode::encode(x).err().map(|e| (e.code, e.place()))))
    }}

    /// Decode `v` with the type `ty`, then encode the result; None if the schema has no such type.
    #[allow(clippy::unnecessary_lazy_evaluations)]
    pub fn roundtrip(ty: &str, v: &::haus::Value) -> Option<Result<crate::suite::Encoded, ::haus::DecodeError>> {{
        let _ = (ty, v);
        None{calls}
    }}

{parts}"#
    );
    let ident = ident(name);
    format!(
        r#"pub mod {ident} {{
    include!(concat!(env!("OUT_DIR"), "/suite_{name}.rs"));

{roundtrip}
    /// The same schema without its attributes.
    pub mod bare {{
        include!(concat!(env!("OUT_DIR"), "/suite_{name}_bare.rs"));

{roundtrip}    }}
}}

"#
    )
}
