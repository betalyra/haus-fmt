//! The Rust runner of the rule fuzzer (fuzz/README.md, "Rules"):
//! `rule_runner FILE` reads lines `TYPE HEX` (a value's haus text as
//! hex-encoded UTF-8) and decodes the value as the official type: its rule,
//! in the rule language (the package's schema.haus, or std/uuid's), checked
//! by the generated code, then the crate's codec, as generated code runs a
//! codec (`haus::de::codec`) after the type's schema, its rule included:
//! `haus_money::MoneyCodec` for `Money`, `haus_money::CurrencyCodec` for
//! `Currency` (an alias in Rust, whose rule `haus::de::codec_ruled` checks),
//! `haus_geo::LatLngCodec` for `LatLng`, `haus_geo::BBoxCodec` for `BBox`, and
//! std/uuid's `haus::uuid::Uuid`, which has no codec. It encodes the result
//! and prints one line each: `ok <canonical form>` or `err <place> <code>
//! <reason>`, the place as `$[1]` and the code of spec §17 (`-` for none): a
//! value a rule rejects is `rule-rejected`, the reason the error's text. The rule fuzzer itself (src/rules.ts) now decodes through the
//! batch-format runners of src/rule-runners.ts; this one checks the
//! generated code and the codecs on the same lines by hand.

use haus::{Codec, Decode, DecodeError, Decoder, Encode, Value};
use std::io::{BufWriter, Write};
use std::{env, fs};

fn unhex(hex: &str) -> Vec<u8> {
    let digit = |c: u8| if c.is_ascii_digit() { c - b'0' } else { c - b'a' + 10 };
    hex.as_bytes().chunks(2).map(|p| digit(p[0]) * 16 + digit(p[1])).collect()
}

fn one_line(s: &str) -> String {
    s.replace(['\n', '\r'], " ")
}

/// The line of a decoding's result: what it encodes back to, or its error.
fn shown<T>(decoded: Result<T, DecodeError>, encode: impl FnOnce(T) -> Result<Value, haus::EncodeError>) -> String {
    match decoded {
        Ok(x) => match encode(x) {
            Ok(encoded) => format!("ok {}", haus::canonical(&encoded)),
            Err(e) => format!("crash encoding failed: {}", one_line(&e.to_string())),
        },
        Err(e) => format!("err {} {} {}", e.place(), e.code, one_line(&e.to_string())),
    }
}

/// Decode with `decode`, through the codec `C`, and encode what it decoded.
fn coded<C: Codec>(v: &Value, decode: fn(&Value, Decoder) -> Result<C::Target, DecodeError>) -> String {
    shown(decode(v, Decoder::default()), |x| C::encode(&x).encode())
}

/// Decode as the generated type `T`, and encode what it decoded.
fn plain<T: Decode + Encode>(v: &Value) -> String {
    shown(T::decode_with(v, Decoder::default()), |x| x.encode())
}

fn line(text: &str) -> String {
    let Some((ty, hex)) = text.split_once(' ') else { return "err $ - bad line".into() };
    let value = match haus::parse_bytes(&unhex(hex)) {
        Ok(mut vs) if vs.len() == 1 => vs.remove(0),
        _ => return "err $ - not a single value".into(),
    };
    type CurrencyRule = haus_money::__haus_rules::Currency;
    match ty {
        "Money" => coded::<haus_money::MoneyCodec>(&value, haus::de::codec::<haus_money::MoneyCodec>),
        "Currency" => {
            coded::<haus_money::CurrencyCodec>(&value, haus::de::codec_ruled::<haus_money::CurrencyCodec, CurrencyRule>)
        }
        "LatLng" => coded::<haus_geo::LatLngCodec>(&value, haus::de::codec::<haus_geo::LatLngCodec>),
        "BBox" => coded::<haus_geo::BBoxCodec>(&value, haus::de::codec::<haus_geo::BBoxCodec>),
        "Uuid" => plain::<haus::uuid::Uuid>(&value),
        _ => format!("crash no type {ty}"),
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let file = env::args().nth(1).ok_or("usage: rule_runner FILE")?;
    let text = fs::read_to_string(file)?;
    let mut out = BufWriter::new(std::io::stdout().lock());
    for l in text.lines().filter(|l| !l.is_empty()) {
        writeln!(out, "{}", line(l))?;
    }
    Ok(())
}
