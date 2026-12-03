//! One schema file's rules alone, as the batch format of the differential
//! runners reads them (spec/rules.md Appendix A): the file is read by the
//! schema file's parser, nothing it names is resolved, and its rules go
//! through every load check of §8. What a runner leaves out of core §14
//! follows the appendix: imports are read for their syntax only, a type
//! defined twice is `rule-invalid`, a case argument naming a type the file
//! doesn't define is `rule-invalid`, `closed < >` is no syntax error, and
//! every other error of reading is `schema-syntax`.
//!
//! A schema binding loads rules with its schemas instead ([`crate::Schema`]).

use super::compile::{Arg, Compiled, Item, Shapes, SingleCase, TypeItem, compile};
use crate::syntax::{self, Ty, TypeDef};
use haus::{ErrorCode as Code, Value};

/// A file's rules, loaded.
#[derive(Debug, Clone)]
pub struct BatchRules {
    compiled: Compiled,
}

/// The codes a batch runner reports for a file that doesn't load.
const RULE_CODES: [Code; 3] = [Code::SchemaSyntax, Code::RuleInvalid, Code::RuleTooLarge];

/// The rules of the schema file `text`, or the code and message of its first error (§8.1).
pub fn load(text: &str) -> Result<BatchRules, (Code, String)> {
    let code = |c: Code| if RULE_CODES.contains(&c) { c } else { Code::SchemaSyntax };
    let file = syntax::parse_for_rules(text).map_err(|e| (code(e.code), e.to_string()))?;
    let shapes = FileShapes { types: &file.types };
    let mut items: Vec<Item> = file.types.iter().enumerate().map(|(i, t)| Item::Type(shapes.item(i, t))).collect();
    items.extend(file.rules.definitions.iter().map(Item::Def));
    items.sort_by_key(Item::pos);
    let compiled = compile(&file.rules.ast, &items, &shapes).map_err(|e| {
        let at = syntax::error(text, e.pos, e.code, e.message);
        (e.code, at.to_string())
    })?;
    Ok(BatchRules { compiled })
}

impl BatchRules {
    /// The value `TYPE(s)`, checked by the rule of `ty` only, not by its
    /// shape: its tag clause (which rejects it, as it has a payload), then
    /// the clause of its case `ty`. None if the file has no type `ty`.
    pub fn check(&self, ty: &str, s: &str) -> Option<Result<(), String>> {
        let rule = self.compiled.rule_of(ty).ok()?;
        let Some(i) = rule else { return Some(Ok(())) };
        let value = Value::string(s).and_then(|s| Value::variant(ty, vec![s]));
        Some(match value {
            Ok(v) => self.compiled.program.check(i as usize, &v),
            Err(e) => Err(e.to_string()),
        })
    }

    /// The value without payload whose tag is `tag`, checked by the tag
    /// clause of `ty` alone (§4.3); a type without one accepts it. None if
    /// the file has no type `ty`.
    pub fn check_tag(&self, ty: &str, tag: &str) -> Option<Result<(), String>> {
        let rule = self.compiled.rule_of(ty).ok()?;
        Some(rule.map_or(Ok(()), |i| self.compiled.program.check_tag(i as usize, tag)))
    }

    pub fn compiled(&self) -> &Compiled {
        &self.compiled
    }
}

/// The types of one file, as written: what binders and examples see.
struct FileShapes<'a> {
    types: &'a [TypeDef],
}

/// The prelude's types without parameters.
const SCALARS: [&str; 16] = [
    "String", "Bytes", "Bool", "Any", "Int", "Decimal", "Float32", "Float64", "Int8", "Int16", "Int32", "Int64",
    "UInt8", "UInt16", "UInt32", "UInt64",
];

impl<'a> FileShapes<'a> {
    fn local(&self, name: &str) -> Option<usize> {
        self.types.iter().position(|t| t.name == name)
    }

    fn arg(&self, ty: &Ty) -> Arg {
        match ty {
            Ty::Name { name, args, .. } if args.is_empty() => {
                match (SCALARS.contains(&name.as_str()), self.local(name)) {
                    (true, _) => Arg::Prelude(name.clone()),
                    (false, Some(i)) => Arg::Named(i),
                    (false, None) => Arg::Undefined(name.clone()),
                }
            }
            _ => Arg::Other,
        }
    }

    fn item(&self, key: usize, t: &'a TypeDef) -> TypeItem<'a> {
        let misplaced = match (t.params.is_empty(), t.direct) {
            (false, _) => Some("has type parameters".to_owned()),
            (true, false) => Some("is not a variant written directly".to_owned()),
            (true, true) => None,
        };
        let cases = match &t.ty {
            Ty::Variant { cases, .. } => {
                cases.iter().map(|c| (c.tag.clone(), c.payload.iter().map(|p| self.arg(p)).collect())).collect()
            }
            _ => vec![],
        };
        TypeItem { name: &t.name, pos: t.pos, misplaced, cases, rule: t.rule.as_deref(), key }
    }

    /// Whether `v` is a value of `ty`, the shape of a type of the file:
    /// record types, inline variants, parameters and other applications,
    /// which a rule never reads, take any value.
    fn fits_ty<'t>(&'t self, mut ty: &'t Ty, v: &Value) -> Result<(), String> {
        // Aliases, followed without recursion.
        loop {
            let Ty::Name { name, args, .. } = ty else { return Ok(()) };
            if !args.is_empty() {
                return self.applied(name, args, v);
            }
            if SCALARS.contains(&name.as_str()) {
                return scalar(name, v);
            }
            let Some(i) = self.local(name) else { return Ok(()) };
            match &self.types[i].ty {
                Ty::Variant { .. } => return self.fits_def(i, v),
                next => ty = next,
            }
        }
    }

    fn applied(&self, name: &str, args: &[Ty], v: &Value) -> Result<(), String> {
        match (name, args, v) {
            ("Maybe", [a], Value::Variant { tag, args }) => match (tag.as_str(), args.as_slice()) {
                ("None", []) => Ok(()),
                ("Some", [x]) => self.fits_ty(a, x),
                _ => Err(format!("expected None or Some(…), found {tag}")),
            },
            ("Maybe", [_], _) => Err("expected None or Some(…)".into()),
            ("Array", [a], Value::Array(xs)) => xs.iter().try_for_each(|x| self.fits_ty(a, x)),
            ("Array", [_], _) => Err("expected an array".into()),
            ("Map", [a], Value::Record(r)) => r.iter().try_for_each(|(_, x)| self.fits_ty(a, x)),
            ("Map", [_], _) => Err("expected a map".into()),
            _ => Ok(()),
        }
    }

    fn fits_def(&self, i: usize, v: &Value) -> Result<(), String> {
        let t = &self.types[i];
        let Ty::Variant { closed, cases, .. } = &t.ty else { return self.fits_ty(&t.ty, v) };
        let Value::Variant { tag, args } = v else { return Err(format!("expected a value of {}", t.name)) };
        match cases.iter().find(|c| c.tag == tag.as_str()) {
            None if *closed => Err(format!("{tag} is not a case of {}", t.name)),
            None => Ok(()),
            Some(c) if c.payload.len() != args.len() => {
                Err(format!("{tag} takes {} arguments, found {}", c.payload.len(), args.len()))
            }
            Some(c) => c.payload.iter().zip(args.iter()).try_for_each(|(p, x)| self.fits_ty(p, x)),
        }
    }
}

impl Shapes for FileShapes<'_> {
    fn single(&self, key: usize) -> Option<SingleCase> {
        let t = &self.types[key];
        match &t.ty {
            Ty::Variant { closed: true, cases, spreads, .. } if t.direct && spreads.is_empty() && cases.len() == 1 => {
                let c = &cases[0];
                Some(SingleCase { tag: c.tag.clone(), args: c.payload.iter().map(|p| self.arg(p)).collect() })
            }
            _ => None,
        }
    }

    fn fits(&self, key: usize, value: &Value) -> Result<(), String> {
        self.fits_def(key, value)
    }
}

/// A value of a type of the prelude without parameters.
fn scalar(name: &str, v: &Value) -> Result<(), String> {
    let ok = match (name, v) {
        ("Any", _) => true,
        ("String", Value::String(_)) | ("Bytes", Value::Bytes(_)) | ("Decimal", Value::Number(_)) => true,
        ("Bool", Value::Variant { tag, args }) => args.is_empty() && (tag == "True" || tag == "False"),
        ("Float32" | "Float64", Value::Number(_)) => true,
        ("Float32" | "Float64", Value::Variant { tag, args }) => {
            args.is_empty() && matches!(tag.as_str(), "NaN" | "Infinity" | "NegInfinity")
        }
        (_, Value::Number(n)) => match integer_range(name) {
            Some((lo, hi)) => n.as_str().parse::<i128>().is_ok_and(|x| lo <= x && x <= hi),
            None => name == "Int" && is_whole(n.as_str()),
        },
        _ => false,
    };
    match ok {
        true => Ok(()),
        false => Err(format!("expected {name}")),
    }
}

fn integer_range(name: &str) -> Option<(i128, i128)> {
    Some(match name {
        "Int8" => (-128, 127),
        "Int16" => (-32768, 32767),
        "Int32" => (i32::MIN.into(), i32::MAX.into()),
        "Int64" => (i64::MIN.into(), i64::MAX.into()),
        "UInt8" => (0, 255),
        "UInt16" => (0, 65535),
        "UInt32" => (0, u32::MAX.into()),
        "UInt64" => (0, u64::MAX.into()),
        _ => return None,
    })
}

/// Whether a number literal is a whole number.
fn is_whole(n: &str) -> bool {
    let digits = n.strip_prefix('-').unwrap_or(n);
    !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit())
}
