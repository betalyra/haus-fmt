//! One schema file's rules alone, as the batch format of the differential
//! runners reads them (spec/rules.md Appendix A): the file is read by the
//! schema file's parser, nothing it names is resolved, and its rules go
//! through every load check of §8. What a runner leaves out of core §14
//! follows the appendix: imports are read for their syntax only, a type
//! defined twice is `rule-invalid`, a ruled type whose shape reaches a type
//! the file doesn't define (or a parameter the type doesn't have), directly
//! or through the types it names, is `rule-invalid`, `closed < >` is no
//! syntax error, and every other error of reading is `schema-syntax`.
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

/// The codes a batch runner reports for a file that doesn't load: a number
/// of the rule language over 1000 characters is `number-too-long` (§3.2).
const RULE_CODES: [Code; 4] = [Code::SchemaSyntax, Code::NumberTooLong, Code::RuleInvalid, Code::RuleTooLarge];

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
        let rule = self.compiled.rule_of(ty)?;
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
        let rule = self.compiled.rule_of(ty)?;
        Some(rule.map_or(Ok(()), |i| self.compiled.program.check_tag(i as usize, tag)))
    }

    pub fn compiled(&self) -> &Compiled {
        &self.compiled
    }
}

/// The output of a batch runner for one rules file (`rules`, its bytes)
/// and its cases, `key` being its number written with five digits:
/// `KEY load ok` and a line per counted case line (`KEY i ok`,
/// `KEY i no HEX`, `KEY i at PATH HEX`, `KEY i err CODE`), or
/// `KEY load err CODE` alone (Appendix A).
///
/// A case line is split at its spaces: the first field is `TYPE`, `@TYPE`
/// or `=TYPE`, the second `HEX` (empty when missing); lines of only
/// whitespace are skipped. `TYPE` tests the value `TYPE(s)` and `@TYPE` the
/// value without payload whose tag is `s`, each with the type's rule only;
/// `=TYPE` decodes the haus text `s` as `TYPE` with the schema decoder (the
/// shape, the parts' rules inside out, then the type's own), with the
/// schema of the file, loaded when the first such line comes.
pub fn run(key: &str, rules: &[u8], cases: &str) -> String {
    let Ok(text) = std::str::from_utf8(rules) else { return format!("{key} load err invalid-utf8\n") };
    let rules = match load(text) {
        Ok(rules) => rules,
        Err((code, _)) => return format!("{key} load err {}\n", code.as_str()),
    };
    let mut whole = Whole { text, schema: None };
    let counted = cases.lines().filter(|l| !l.bytes().all(|b| b.is_ascii_whitespace()));
    let lines = counted.enumerate().map(|(i, line)| format!("{key} {i} {}\n", case(&rules, &mut whole, line)));
    std::iter::once(format!("{key} load ok\n")).chain(lines).collect()
}

const NOT_A_TYPE: &str = "not a type of these rules";

fn hex(s: &str) -> String {
    s.bytes().map(|b| format!("{b:02x}")).collect()
}

/// Lowercase hex only: an odd length or another character is no hex.
fn unhex(h: &str) -> Option<Vec<u8>> {
    let digit = |c: u8| match c {
        b'0'..=b'9' => Some(c - b'0'),
        b'a'..=b'f' => Some(c - b'a' + 10),
        _ => None,
    };
    let bs = h.as_bytes();
    match bs.len() % 2 {
        0 => bs.chunks(2).map(|p| Some(digit(p[0])? * 16 + digit(p[1])?)).collect(),
        _ => None,
    }
}

/// One case line's result.
fn case(rules: &BatchRules, whole: &mut Whole, line: &str) -> String {
    let mut fields = line.split(' ');
    let ty = fields.next().unwrap_or_default();
    let h = fields.next().unwrap_or_default();
    let text = match unhex(h).map(String::from_utf8) {
        Some(Ok(text)) => text,
        Some(Err(_)) => return "err invalid-utf8".to_owned(),
        None => return "err bad-hex".to_owned(),
    };
    let verdict = |r: Option<Result<(), String>>| match r {
        None => format!("no {}", hex(NOT_A_TYPE)),
        Some(Ok(())) => "ok".to_owned(),
        Some(Err(message)) => format!("no {}", hex(&message)),
    };
    if let Some(ty) = ty.strip_prefix('@') {
        return verdict(rules.check_tag(ty, &text));
    }
    if let Some(ty) = ty.strip_prefix('=') {
        return match rules.compiled.rule_of(ty) {
            None => format!("no {}", hex(NOT_A_TYPE)),
            Some(_) => whole.decode(ty, &text),
        };
    }
    verdict(rules.check(ty, &text))
}

/// The file's schema, for `=TYPE` lines: loaded once, when the first one comes.
struct Whole<'t> {
    text: &'t str,
    schema: Option<Result<crate::Schema, String>>,
}

impl Whole<'_> {
    fn decode(&mut self, ty: &str, text: &str) -> String {
        let source = self.text;
        let schema = self.schema.get_or_insert_with(|| {
            crate::Schema::parse(source).map_err(|e| e.code().map_or("schema-syntax", |c| c.as_str()).to_owned())
        });
        let schema = match schema {
            Ok(s) => s,
            Err(code) => return format!("err {code}"),
        };
        let value = match haus::parse_one(text) {
            Ok(v) => v,
            Err(e) => return format!("err {}", e.code.as_str()),
        };
        // The type's own rule rejects at `$`; another's (`type Alias = Pos`) gives `at $`.
        let id = schema.definition(ty).map(|d| d.id.clone());
        match schema.decode(ty, &value) {
            Ok(_) => "ok".to_owned(),
            Err(e) if e.code == Code::RuleRejected => {
                let own = e.rejection().is_some_and(|r| Some(r.type_id()) == id.as_deref());
                match (e.path_string().as_str(), own) {
                    ("$", true) => format!("no {}", hex(&e.message)),
                    (path, _) => format!("at {path} {}", hex(&e.message)),
                }
            }
            Err(e) => format!("err {}", e.code.as_str()),
        }
    }
}

/// The types of one file, as written: what binders and examples see.
struct FileShapes<'a> {
    types: &'a [TypeDef],
}

/// The prelude's types with parameters.
const GENERIC: [&str; 6] = ["Array", "Map", "Maybe", "Result", "Secret", "Stream"];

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
                    (false, None) => Arg::Other,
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
        let undefined = self.undefined(t);
        TypeItem { name: &t.name, pos: t.pos, misplaced, cases, rule: t.rule.as_deref(), key, undefined }
    }

    /// A name the type's shape reaches, directly or through the types it
    /// names, that the file doesn't define: a type that is neither the
    /// file's nor the prelude's (imports are not resolved here), or a
    /// parameter the type naming it doesn't have (`closed < T tring >`).
    fn undefined(&self, def: &'a TypeDef) -> Option<String> {
        // Through the types it names, each once, without recursion; each
        // part with the parameters of the definition it is written in.
        let (mut todo, mut seen) = (vec![(&def.ty, &def.params)], std::collections::HashSet::new());
        while let Some((t, params)) = todo.pop() {
            match t {
                Ty::Name { name, args, .. } => {
                    todo.extend(args.iter().map(|a| (a, params)));
                    if SCALARS.contains(&name.as_str()) || GENERIC.contains(&name.as_str()) {
                        continue;
                    }
                    match self.local(name) {
                        Some(i) if seen.insert(i) => todo.push((&self.types[i].ty, &self.types[i].params)),
                        Some(_) => {}
                        None => return Some(name.clone()),
                    }
                }
                Ty::Param { name, .. } if !params.contains(name) => return Some(name.clone()),
                Ty::Param { .. } => {}
                Ty::Record { fields, .. } => todo.extend(fields.iter().map(|f| (&f.ty, params))),
                Ty::Variant { cases, .. } => todo.extend(cases.iter().flat_map(|c| &c.payload).map(|p| (p, params))),
            }
        }
        None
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
